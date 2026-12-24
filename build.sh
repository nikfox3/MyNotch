#!/bin/sh
# Rebuild, sign with the stable "MyNotch Dev" certificate, and relaunch MyNotch.
cd "$(dirname "$0")" || exit 1
swift build -c release 2>&1 | grep -E "error:|Build" ; [ -x .build/release/MyNotch ] || exit 1
pkill MyNotch; sleep 0.5
cp .build/release/MyNotch MyNotch.app/Contents/MacOS/ || exit 1
cp Resources/AppIcon.icns MyNotch.app/Contents/Resources/ && \
codesign -s "MyNotch Dev" --force --deep MyNotch.app   # never use "-s -": ad-hoc signing resets macOS permissions
open MyNotch.app
