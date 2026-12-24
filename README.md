# MyNotch

## Install

1. Download `MyNotch.dmg` from the [latest release](https://github.com/nikfox3/MyNotch/releases/latest).
2. Open it and drag MyNotch onto Applications.
3. First launch: right-click MyNotch in Applications, choose **Open**, then **Open** again. (The app is signed with a self-signed certificate, not notarized by Apple, so macOS asks once.)
4. Allow the permission prompts as you use each feature (Reminders, Automation for browser audio, camera for the mirror, local network for Home Assistant).

Requires an Apple Silicon Mac on macOS 14 or later. Everything works without setup except Home Assistant lights and Claude Code instant status, which are optional (see Configuration).

A notch app for macOS (SwiftUI/AppKit): media controls for every audio source, clipboard history, file shelf, timers, Mac care tools, Home Assistant lights, and a Claude Code tab with live agent status. Single source file: `Sources/MyNotch/main.swift`.

## Build and run

- `./build.sh` builds, signs with a self-signed "MyNotch Dev" certificate (a stable signature keeps macOS permissions across rebuilds), copies the icon and relaunches.
- `MyNotch.app` is not in git. Create the bundle once with `Contents/MacOS`, `Contents/Resources` and `Info.plist.backup` as `Contents/Info.plist`, then add the Now Playing helper below.
- Now Playing comes from [ungive/mediaremote-adapter](https://github.com/ungive/mediaremote-adapter) (BSD-3). Put `MediaRemoteAdapter.framework` and `mediaremote-adapter.pl` in `MyNotch.app/Contents/Resources`, with its license.
- `swift tools/make-icon.swift Resources/AppIcon.icns` redraws the icon.
- `MyNotch --snapshot out.png [--style nothing|glow] [--tab N] [--settings 1]` renders the notch to a PNG (native controls show as placeholders).

## Screenshots

Two looks, switchable in Settings. All screenshots use made-up demo data.

**Glow** (soft accent glow, six accent colors)

| | |
|---|---|
| ![Home](docs/screenshots/glow-home.png) | ![Media](docs/screenshots/glow-media.png) |
| Home: now playing, files, clipboard, disk, running agents | Media: every audio source with volume, mute and pause |
| ![Clipboard](docs/screenshots/glow-clipboard.png) | ![Code](docs/screenshots/glow-code.png) |
| Clipboard history (password managers skipped) | Claude Code sessions with live status |
| ![Tools](docs/screenshots/glow-tools.png) | ![This Mac](docs/screenshots/glow-mac.png) |
| Tools: weather, reminders, timers, capture, launcher | This Mac: storage, memory, CPU, network, clean up |
| ![Lights](docs/screenshots/glow-lights.png) | ![Settings](docs/screenshots/glow-settings.png) |
| Home Assistant lights | Settings: city, sounds, style, accent, Home Assistant |

**Nothing** (monochrome dot-matrix type and a Glyph Matrix, red only for "needs you")

| | |
|---|---|
| ![Home](docs/screenshots/nothing-home.png) | ![Media](docs/screenshots/nothing-media.png) |
| ![Clipboard](docs/screenshots/nothing-clipboard.png) | ![Code](docs/screenshots/nothing-code.png) |
| ![Settings](docs/screenshots/nothing-settings.png) | |

## Connect Home Assistant (optional)

1. In Home Assistant, click your name at the bottom of the sidebar, open the **Security** tab, scroll to **Long-lived access tokens**, choose **Create token**, name it "MyNotch" and copy it (it is shown only once).
2. In MyNotch, open the notch, click the gear icon (or click the MyNotch icon in the menu bar) to open Settings.
3. In the **Home Assistant** row, enter your address (for example `http://homeassistant.local:8123`) and paste the token, then click **Save**.
4. Open the lightbulb tab. Your lights and scripts appear there.

The token goes into your macOS Keychain and stays on this Mac. To remove it, delete the "MyNotch" item in the Keychain Access app, or revoke the token in your Home Assistant profile.

## Configuration (all local, none in this repo)

- Home Assistant: enter the URL and a long-lived access token in Settings. The token is stored in your macOS Keychain (this device only, never in a file or synced); the URL is saved in `~/Library/Application Support/MyNotch/ha.json`.
- Weather city, sounds, style and accent are set in the in-app Settings (gear in the notch header, or click the menu bar icon).
- Claude Code hooks: copy `hooks/hook.sh` and `hooks/perm.sh` to `~/Library/Application Support/MyNotch/` and register them in `~/.claude/settings.json` (UserPromptSubmit, Stop, Notification, PostToolUse and SessionEnd call `hook.sh <Event>`; PermissionRequest calls `perm.sh` with a 30 second timeout). `perm.sh` shows Allow/Deny in the notch for 20 seconds and otherwise leaves Claude's normal prompt untouched.

## Privacy

MyNotch has no analytics, accounts or telemetry, and nothing it reads leaves your Mac except the requests below.

- Weather: the city you type, then its coordinates, go to open-meteo.com. Nothing else.
- Album art and video thumbnails are downloaded from the address the playing media provides.
- Home Assistant: requests go only to the URL you enter in Settings; the token lives in your Keychain. Prefer an `https://` address; with plain `http://` the token travels unencrypted on your network.
- Clipboard history is kept in memory only and skips password managers. Browser tab titles and URLs are read locally through Apple Events and never sent anywhere.
- The Claude Code hooks are optional, local to your Mac, and only write small log files in `~/Library/Application Support/MyNotch/`.

## Download

[**Download MyNotch.dmg**](https://github.com/nikfox3/MyNotch/releases/latest/download/MyNotch.dmg) (latest release, Apple Silicon, macOS 14+). Install steps are at the top of this page.
