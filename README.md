# Siri Attention Guard

On the macOS 27 Siri beta, opening a conversation or sending a message can bring MacParakeet's window to the front. This guard briefly hides MacParakeet before Siri input reaches it, then restores it.

**Vibe coded, not independently audited — use at your own risk.** Built on [siri-flow-guard](https://github.com/shivexe/siri-flow-guard); see Credits.

## What causes it

Siri asks `intelligencecontextd` for on-screen context. MacParakeet keeps a floating overlay on screen even when its main UI isn't focused; the context service then sends an `aevt/rapp` reopen event, which raises MacParakeet.

## What the guard does

Runs outside both apps. Before a Siri mouse click or Return reaches Siri it briefly hides MacParakeet so its overlay isn't in the context snapshot; input is forwarded unchanged; nothing else is touched. MacParakeet is restored after ~0.5 s, or before the next key, modifier, Dock, or MacParakeet interaction. A window you opened yourself is never hidden; if hiding takes >60 ms the input passes and it's restored. Optional **Notify when hiding**.

**Only a floating overlay is hidden.** An app with only ordinary windows can't be guarded. If window names can't be read, nothing is hidden.

## Requirements

macOS 27 Siri beta · MacParakeet · Xcode Command Line Tools. App minimum is macOS 27. One app is both guard and menu bar; permissions cover both. Only one app is guarded.

## Install

```sh
git clone https://github.com/smailpouri/siri-attention-guard.git
cd siri-attention-guard
./guard.sh build
```

No fork needed. Then grant `Siri Attention Guard.app` **Accessibility, Input Monitoring, and Screen Recording** (all three required; not covered by Terminal; re-add after rebuild/move, as the code signature changes). It reads window names only — no screenshots, typed text, audio, or conversation content are saved.

```sh
./guard.sh start      # + approve Login Items & Extensions
./guard.sh status
./guard.sh stop       # restores temporary hide + disables login
```

## Verifying it works

1. `./guard.sh status`: `accessibility=true screen-recording=true input-monitoring=true`, `tap-enabled=true`.
2. With MacParakeet's overlay visible, open Siri and click inside it — it shouldn't jump forward; open its own window — it stays.
3. Optional: menu bar → **Notify when hiding** → test "Notifications on", then "Hid <app>". If silent, check System Settings → Notifications.
4. Log `~/Library/Logs/siri-attention-guard.log` (`pre-hidden` / `skipped` / `restored` / `hide-timeout`). Nothing is stored off your Mac.

## Notifications

menu bar → **Notify when hiding**, off by default. Banner via `osascript` (not a modal); no extra permission; nothing leaves your Mac. If nothing appears, check Notifications settings (allow Script Editor / `osascript`, disable Focus).

## Menu bar

`./guard.sh menu` (or double-click the app). Guard on/off · target · Choose Target App · status · Guard at login · Menu bar at login · **Notify when hiding** · Quit. Two processes is normal. Target is `com.macparakeet.MacParakeet`; **Other…** for any bundle id; changing restarts. Config at `/var/folders/.../T/siri-attention-guard-<uid>.conf`; `./guard.sh set-target <id>` merges it (preserves other keys, copies to `guard.conf`).

## Signing & release

Default ad-hoc; keychain untouched. Optional: `SIRI_GUARD_SIGN_IDENTITY="<identity>" ./guard.sh build`, or a git-ignored `signing.env`. `./guard.sh release` → `.build/release/` + `.build/Siri-Attention-Guard.zip`, ad-hoc, ignores `signing.env`, rejects `Authority`, no Team ID, no `/Users/`; your local app/permissions untouched. **Not notarized** — right-click → Open once, or `xattr -d com.apple.quarantine "Siri Attention Guard.app"`. Notarization needs a Developer ID (Team ID).

## Scope

Tested on macOS 27 Siri beta + MacParakeet. Other apps need a floating overlay; window layouts vary. Workaround for the verified Siri + MacParakeet case; other Siri entry paths/future betas may need changes; a real fix needs Apple.

## Credits & License

Inspired by [siri-flow-guard](https://github.com/shivexe/siri-flow-guard) (@shivexe), same Siri-context reopen for Wispr Flow; substantially rewritten for MacParakeet (login service, menu bar, tests, release). Upstream has no license and hasn't answered ([shivexe/siri-flow-guard#1](https://github.com/shivexe/siri-flow-guard/issues/1)); MIT covers original work here.

MIT — see LICENSE.

## Testing

```sh
swift test
python3 -m unittest tests.test_guard_control
python3 -m unittest tests.test_signing_policy
python3 -m unittest tests.test_set_target
```
