# Siri Attention Guard

On the macOS 27 Siri beta, opening a conversation or sending a message can bring MacParakeet's window to the front. This guard prevents that by briefly hiding MacParakeet before Siri input reaches it.

## AI disclosure

This project was vibe coded (built with AI coding assistance), building on [siri-flow-guard](https://github.com/shivexe/siri-flow-guard). It is covered by automated tests but not independently audited — use at your own risk.

## What causes it

Siri asks `intelligencecontextd` for on-screen context. MacParakeet keeps a floating overlay window on screen even when its main UI is not focused. In the failing sequence, the context service selects MacParakeet, requests a background App Intents connection, and macOS sends the already-running MacParakeet process an `aevt/rapp` reopen event, bringing its window forward.

## What the guard does

The guard runs outside both apps. Before a mouse click in Siri or a Return keypress reaches Siri, it briefly hides MacParakeet so its overlay window is absent from the context snapshot. It forwards the original input unchanged. Clicks anywhere else pass through without hiding anything. A MacParakeet window you opened yourself is never hidden, and if the guard cannot read window names it does nothing at all. MacParakeet is restored after a short interval, or before the next key, modifier, Dock, or MacParakeet interaction. This lets MacParakeet's dictation shortcut keep working in Siri.

It leaves an already-open window or an intentionally hidden MacParakeet alone.

## Install

The script builds one small local macOS app. That single app is both the background guard and the menu bar front-end, so the permissions you grant cover both.

Requirements: **macOS 27 Siri beta** (the only version with the Siri app this guards against), MacParakeet, and Xcode Command Line Tools (`xcode-select --install` if needed).

```sh
git clone https://github.com/smailpouri/siri-attention-guard.git
cd siri-attention-guard
./guard.sh build
```

No fork needed; clone the public repo directly.

In **System Settings → Privacy & Security**, add `Siri Attention Guard.app` from this cloned folder to **Accessibility**, **Input Monitoring**, and **Screen & System Audio Recording**, and enable each switch. All three are required: the guard uses an active event tap, which macOS only allows with Accessibility, and it reads window names with Screen Recording access (it does not save screenshots). macOS treats this login service separately from Terminal, so Terminal's existing permissions do not cover it. The guard checks all three and will not start until they are granted.

Then run:

```sh
./guard.sh start
./guard.sh status
```

`start` registers the background guard with macOS (System Settings → General → Login Items & Extensions) and starts it at login. The guard keeps running even if you never open the menu bar app. `status` reports the guard process, event tap, and MacParakeet window state. `stop` unregisters the login service, shuts down the guard, restores any temporary hide, and disables startup at login:

```sh
./guard.sh stop
```

macOS may ask you to approve **Siri Attention Guard** under Login Items & Extensions the first time. Approve it there; no administrator prompt is needed.

If you rebuild or move the app, macOS may ask you to remove and re-add it in those permission lists because a locally built app's code signature changes. The diagnostic log is `~/Library/Logs/siri-attention-guard.log`; the guard writes it directly, so the app bundle contains no user-specific paths. Generated files and logs stay local and are excluded from Git.

### Verifying it works

1. **Permissions** — `./guard.sh status` shows `accessibility=true screen-recording=true input-monitoring=true`. All three are required; the guard refuses to start without them.
2. **Running** — `./guard.sh status` shows `Guard: running`, `tap-enabled=true`, and the target app. `Guard at login` is enabled once `./guard.sh start` has been approved.
3. **The actual behavior** — with MacParakeet running and its floating overlay visible, open Siri and click inside it. MacParakeet should not jump to the front. Open MacParakeet's own window: it should stay.
4. **Notifications (optional)** — menu bar → **Notify when hiding**. You should immediately see a test notification. Then, each time the guard hides something, you should see `Hid <app>`. If not, check System Settings → Notifications.
5. **Log** — `~/Library/Logs/siri-attention-guard.log` records `pre-hidden`, `skipped`, `restored`, and `hide-timeout` lines.

### Stable code signing (optional)

By default `./guard.sh build` signs the app ad-hoc and never looks at your keychain. That keeps the project self-contained, but every rebuild changes the app's code identity, so macOS can treat the new build as a different app and you may have to re-add it to the permission lists.

If you have your own signing certificate and want permissions to survive rebuilds, opt in explicitly:

```sh
SIRI_GUARD_SIGN_IDENTITY="Apple Development: Your Name (TEAMID)" ./guard.sh build
```

Or put that same line in a local `signing.env` file next to `guard.sh`. `signing.env` is git-ignored and is never part of the published project.

### Building a public release

`./guard.sh release` builds a separate copy in `.build/release/` with ad-hoc signing, deliberately ignoring `signing.env` and `SIRI_GUARD_SIGN_IDENTITY`, and writes `.build/Siri-Attention-Guard.zip`. The zip contains no certificate authority or Team ID, so it carries no personal account association and is safe to attach to a GitHub Release. Your local `Siri Attention Guard.app` and its permissions are not touched.

```sh
./guard.sh release
```

The command refuses to publish if the resulting signature still contains an `Authority` field or if the bundle contains an absolute `/Users/` path.

Because the release is ad-hoc signed rather than Developer ID signed and notarized, Gatekeeper may block the first launch on another Mac. That is the deliberate trade-off for an identity-free build: the user opens it once with **right-click → Open**, or clears the quarantine flag:

```sh
xattr -d com.apple.quarantine "Siri Attention Guard.app"
```

Notarization would require a Developer ID certificate and an Apple account, which would put a Team ID back into the distributed app.

## Menu bar app

Double-click `Siri Attention Guard.app`, or run `./guard.sh menu`, to show the menu bar UI. If the background guard is already running, macOS sends a reopen event to it and the guard opens the UI as a separate instance, so the normal app launch still works. Only one menu bar icon appears.

- **Start Guarding / Stop Guarding** — toggles the background guard.
- **Target: …** — shows the app currently being guarded, using its real name when it is running.
- **Choose Target App** — pick MacParakeet or use **Other…** to type any bundle identifier. Changing the target while the guard is running restarts it with the new target.
  - MacParakeet is `com.macparakeet.MacParakeet` (verified locally). For any other app, look up its identifier in `<App>.app/Contents/Info.plist` (`CFBundleIdentifier`) and enter it via **Other…**.
  - MacParakeet exposes a floating overlay window, so the guard hides it only when that overlay is visible and the main window is closed. A window you opened yourself is never hidden. Another app can be targeted, but it needs a similar floating overlay for the guard to recognise. Only MacParakeet has been tested end-to-end so far.
- **Status** — reports whether a guard process is currently active.
- **Guard at login** — the background guard's login-service state.
- **Menu bar at login** — optional; makes the menu bar UI open at login too. It is off by default so only the guard runs in the background.
- **Notify when hiding** — optional; off by default. When on, posts a macOS notification ("Hid MacParakeet") each time the guard briefly hides the target, plus a test notification ("Notifications on") when you switch it on. Uses a notification banner via `osascript`, not a modal; nothing is sent off your Mac. If nothing appears, check **System Settings → Notifications** (allow notifications for Script Editor / `osascript`, and turn off Focus) — the app doesn't request a separate notification permission.
- **Quit Siri Attention Guard** — closes the menu bar UI only. The background guard keeps running; that is intentional.

While the menu bar UI is open, Activity Monitor shows two processes: the background guard and the menu bar UI. Quitting the UI leaves only the guard. This is expected, not a duplicate guard.

Only one app is guarded at a time, so there is no conflict handling between multiple apps.

The selected target is written to the same config file the guard reads:
`/var/folders/.../T/siri-attention-guard-<uid>.conf`. `./guard.sh set-target <bundle-id>` writes the same file (and keeps a copy in `guard.conf`).

```sh
./guard.sh build
open "Siri Attention Guard.app"   # or: ./guard.sh menu
```

## Scope

Tested end-to-end on the macOS 27 Siri beta with MacParakeet. Another app can be selected through **Other…**, but the guard only hides a floating overlay window, so the target needs one; an app with only ordinary windows is left alone. Window layouts vary, so the heuristics may need tuning per app.

This is a workaround for the verified Siri and MacParakeet interaction. If hiding the target takes more than 60 ms, the guard passes the input and restores it. Other Siri entry paths and future beta versions may need changes. The underlying background reopen behavior needs an Apple-level fix.

## Credits

Inspired by [siri-flow-guard](https://github.com/shivexe/siri-flow-guard), which documents the same Siri context-reopen behavior for Wispr Flow. This project targets MacParakeet and has been substantially rewritten, including the login service, menu bar UI, tests, and release tooling. Upstream `siri-flow-guard` has no license and hasn't answered ([shivexe/siri-flow-guard#1](https://github.com/shivexe/siri-flow-guard/issues/1)); MIT here applies to original work in this repo.

## License

MIT — see [LICENSE](LICENSE).

## Testing

```sh
swift test
python3 -m unittest tests.test_guard_control
python3 -m unittest tests.test_signing_policy
```