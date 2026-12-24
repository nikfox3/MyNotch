# MyNotch

A notch app for macOS (SwiftUI/AppKit): media controls for every audio source, clipboard history, file shelf, timers, Mac care tools, Home Assistant lights, and a Claude Code tab with live agent status. An original take on the idea behind NotchOne; no code or assets were copied. Single source file: `Sources/MyNotch/main.swift`.

## Build and run

- `./build.sh` builds, signs with a self-signed "MyNotch Dev" certificate (a stable signature keeps macOS permissions across rebuilds), copies the icon and relaunches.
- `MyNotch.app` is not in git. Create the bundle once with `Contents/MacOS`, `Contents/Resources` and `Info.plist.backup` as `Contents/Info.plist`, then add the Now Playing helper below.
- Now Playing comes from [ungive/mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD-3). Put `MediaRemoteAdapter.framework` and `mediaremote-adapter.pl` in `MyNotch.app/Contents/Resources`, with its license.
- `swift tools/make-icon.swift Resources/AppIcon.icns` redraws the icon.
- `MyNotch --snapshot out.png [--style nothing|glow] [--tab N] [--settings 1]` renders the notch to a PNG (native controls show as placeholders).

## Configuration (all local, none in this repo)

- Home Assistant: `~/Library/Application Support/MyNotch/ha.json` as `{"url": "...", "token": "..."}`, chmod 600.
- Weather city, sounds, style and accent are set in the in-app Settings (gear in the notch header, or click the menu bar icon).
- Claude Code hooks: copy `hooks/hook.sh` and `hooks/perm.sh` to `~/Library/Application Support/MyNotch/` and register them in `~/.claude/settings.json` (UserPromptSubmit, Stop, Notification, PostToolUse and SessionEnd call `hook.sh <Event>`; PermissionRequest calls `perm.sh` with a 30 second timeout). `perm.sh` shows Allow/Deny in the notch for 20 seconds and otherwise leaves Claude's normal prompt untouched.
