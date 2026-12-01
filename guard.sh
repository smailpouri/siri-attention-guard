#!/bin/sh
set -eu
GUARD_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
GUARD_APP=${SIRI_GUARD_APP:-"$GUARD_DIR/Siri Attention Guard.app"}
GUARD_BINARY="$GUARD_APP/Contents/MacOS/SiriAttentionGuard"
GUARD_SOURCE="$GUARD_DIR/Sources/AttentionGuard/guard.swift"
GUARD_MODE=${1:-observe}
GUARD_FORCE=${2:-}
CONFIG_FILE="$GUARD_DIR/guard.conf"

case "$GUARD_MODE" in
  build)
    mkdir -p "$GUARD_APP/Contents/MacOS" "$GUARD_APP/Contents/Resources"
    if [ -f "$GUARD_DIR/assets/icon.png" ]; then
      ICONSET="$GUARD_DIR/.build/AppIcon.iconset"
      mkdir -p "$ICONSET"
      for spec in \
        '16 icon_16x16.png' \
        '32 icon_16x16@2x.png' \
        '32 icon_32x32.png' \
        '64 icon_32x32@2x.png' \
        '128 icon_128x128.png' \
        '256 icon_128x128@2x.png' \
        '256 icon_256x256.png' \
        '512 icon_256x256.png' \
        '512 icon_512x512.png' \
        '1024 icon_512x512.png'; do
        set -- $spec
        /usr/bin/sips -s format png -z "$1" "$1" "$GUARD_DIR/assets/icon.png" --out "$ICONSET/$2" >/dev/null 2>&1 || true
      done
      /usr/bin/iconutil -c icns "$ICONSET" -o "$GUARD_APP/Contents/Resources/AppIcon.icns" 2>/dev/null || true
    fi
    /usr/bin/python3 - "$GUARD_APP/Contents/Info.plist" <<'PY'
import plistlib
import sys

data = {
    'CFBundleExecutable': 'SiriAttentionGuard',
    'CFBundleIdentifier': 'com.github.siri-attention-guard',
    'CFBundleIconFile': 'AppIcon.icns',
    'CFBundleName': 'Siri Attention Guard',
    'CFBundlePackageType': 'APPL',
    'CFBundleShortVersionString': '1.0',
    'CFBundleVersion': '1',
    'LSMinimumSystemVersion': '27.0',
    'LSUIElement': True,
}
with open(sys.argv[1], 'wb') as stream:
    plistlib.dump(data, stream)
PY
    /usr/bin/xcrun swiftc -O -swift-version 6 "$GUARD_SOURCE" "$GUARD_DIR"/Sources/SiriAttentionGuard/main.swift "$GUARD_DIR"/Sources/SiriAttentionGuard/GuardManager.swift "$GUARD_DIR"/Sources/SiriAttentionGuard/MenuBarController.swift -o "$GUARD_BINARY"
    # The guard agent runs the same executable as the menu bar app. That keeps
    # the app's TCC grants (Accessibility, Input Monitoring, Screen Recording)
    # valid for the background process. Double-clicking the app while the
    # guard is running is handled by the guard's reopen handler, which opens
    # the menu bar UI as a separate instance.
    # Remove helpers from earlier layouts so only the main executable remains.
    rm -rf "$GUARD_APP/Contents/Library/LoginItems"
    rm -f "$GUARD_APP/Contents/MacOS/SiriAttentionGuardAgent"
    # SMAppService.agent(plistName:) requires the agent plist inside the app
    # bundle, so write it before signing (the signature seals the bundle).
    mkdir -p "$GUARD_APP/Contents/Library/LaunchAgents"
    "$GUARD_BINARY" --print-bundle-agent-plist > "$GUARD_APP/Contents/Library/LaunchAgents/com.github.siri-attention-guard.plist"
    # Codesigning is ad-hoc by default and nothing here inspects the keychain.
    # Ad-hoc is fine for local use; macOS TCC grants then have to be re-added
    # after a rebuild because the cdhash changes every time.
    # A contributor who wants a stable identity opts in explicitly, either with
    #   SIRI_GUARD_SIGN_IDENTITY="<identity>" ./guard.sh build
    # or by putting that line in a local, git-ignored signing.env file.
    if [ -f "$GUARD_DIR/signing.env" ] && [ -z "${SIRI_GUARD_SKIP_SIGNING_ENV:-}" ]; then
      . "$GUARD_DIR/signing.env"
    fi
    SIGN_ID=${SIRI_GUARD_SIGN_IDENTITY:-}
    if [ -n "$SIGN_ID" ]; then
      /usr/bin/codesign --force --sign "$SIGN_ID" "$GUARD_APP"
    else
      /usr/bin/codesign --force --sign - "$GUARD_APP"
    fi
    ;;
  set-target)
    TARGET=${2:-}
    if [ -z "$TARGET" ]; then
      if [ -f "$CONFIG_FILE" ]; then
        /usr/bin/python3 -c "import json; print(json.load(open('$CONFIG_FILE'))['targetBundleID'])"
      else
        echo "Default: com.macparakeet.MacParakeet"
      fi
      printf '%s\n' 'Usage: ./guard.sh set-target <bundle-id>' 'Example: ./guard.sh set-target com.macparakeet.MacParakeet' >&2
      exit 0
    fi
    TARGET="$TARGET" CONFIG_FILE="$CONFIG_FILE" /usr/bin/python3 - <<'PYSCRIPT'
import json, os, tempfile

def load(path):
    try:
        with open(path) as f:
            return json.load(f)
    except Exception:
        return {}

target = os.environ["TARGET"]
config = os.environ["CONFIG_FILE"]

# Read-modify-write so other keys (for example notifyOnHide) are preserved.
local = load(config)
local["targetBundleID"] = target
with open(config, "w") as f:
    json.dump(local, f)

dst = os.path.join(tempfile.gettempdir(), "siri-attention-guard-{}.conf".format(os.getuid()))
shared = load(dst)
shared["targetBundleID"] = target
with open(dst, "w") as f:
    json.dump(shared, f)

print("Config saved to " + config)
print("Config merged to " + dst)
PYSCRIPT
    ;;
  release)
    # Builds a public, ad-hoc-signed copy for GitHub Releases. The local
    # "Siri Attention Guard.app" and its TCC grants are left untouched.
    RELEASE_DIR="$GUARD_DIR/.build/release"
    RELEASE_APP="$RELEASE_DIR/Siri Attention Guard.app"
    RELEASE_ZIP="$GUARD_DIR/.build/Siri-Attention-Guard.zip"
    rm -rf "$RELEASE_DIR" "$RELEASE_ZIP"
    mkdir -p "$RELEASE_DIR"
    # Ignore signing.env and any identity exported in the environment so the
    # distributed binary carries no personal certificate or Team ID.
    env -u SIRI_GUARD_SIGN_IDENTITY SIRI_GUARD_SKIP_SIGNING_ENV=1 \
      SIRI_GUARD_APP="$RELEASE_APP" "$0" build
    if /usr/bin/codesign -dv --verbose=4 "$RELEASE_APP" 2>&1 | grep -q '^Authority='; then
      echo "error: release build is certificate-signed; refusing to publish" >&2
      exit 1
    fi
    if grep -rq "/Users/" "$RELEASE_APP" 2>/dev/null; then
      echo "error: release build contains an absolute user path; refusing to publish" >&2
      exit 1
    fi
    /usr/bin/ditto -c -k --keepParent "$RELEASE_APP" "$RELEASE_ZIP"
    echo "Release build: $RELEASE_ZIP"
    echo "Signature: ad-hoc (no Authority or TeamIdentifier)"
    ;;
  menu)
    # The guard and the menu bar UI share one bundle. `open -n` forces a new
    # UI instance; the UI's own flock prevents duplicate icons.
    if "$GUARD_BINARY" --ui-status 2>/dev/null | grep -q "ui=running"; then
      echo "Menu bar app already running."
    else
      /usr/bin/open -n "$GUARD_APP"
      echo "Menu bar app opened."
    fi
    ;;
  run|observe|start|stop|status)
    # Only start/run need a fresh build. status/stop must never rebuild or
    # re-sign the app behind a running guard.
    case "$GUARD_MODE" in
      run|observe|start)
        newest=$(ls -t "$GUARD_SOURCE" "$GUARD_DIR"/Sources/SiriAttentionGuard/main.swift "$GUARD_DIR"/Sources/SiriAttentionGuard/GuardManager.swift "$GUARD_DIR"/Sources/SiriAttentionGuard/MenuBarController.swift 2>/dev/null | head -1)
        if [ ! -x "$GUARD_BINARY" ] || { [ -n "$newest" ] && [ "$newest" -nt "$GUARD_BINARY" ]; } || [ "$0" -nt "$GUARD_BINARY" ]; then
          "$0" build
        fi
        ;;
    esac
    # Copy config file to shared temp location so the binary can read it
    if [ -f "$CONFIG_FILE" ]; then
      /usr/bin/python3 -c "
import json, tempfile, os, shutil
src = '$CONFIG_FILE'
dst = os.path.join(tempfile.gettempdir(), 'siri-attention-guard-{}.conf'.format(os.getuid()))
shutil.copy2(src, dst)
"
    fi
    case "$GUARD_MODE" in
      start|stop|status) if [ "$GUARD_FORCE" = "--force" ]; then SIRI_GUARD_FORCE=1 exec /usr/bin/python3 "$GUARD_DIR/guard-control.py" "$GUARD_MODE" "$GUARD_BINARY"; else exec /usr/bin/python3 "$GUARD_DIR/guard-control.py" "$GUARD_MODE" "$GUARD_BINARY"; fi ;;      *) exec "$GUARD_BINARY" "--$GUARD_MODE" ;;
    esac
    ;;
  *) printf '%s\n' 'Usage: ./guard.sh start|stop|status|menu|run|observe|set-target|build|release' 'start installs a login service; stop removes it.' 'menu opens the menu bar app.' 'run/observe stop with Ctrl-C.' 'set-target <bundle-id> configures which app to guard.' 'release builds an ad-hoc app zip for GitHub Releases.' >&2; exit 64 ;;
esac