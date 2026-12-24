#!/bin/sh
# Builds MyNotch.dmg: the app next to an Applications shortcut, with an arrow background, so users drag to install.
cd "$(dirname "$0")/.." || exit 1
set -e
V=MyNotch; STAGE=$(mktemp -d)/dmg; mkdir -p "$STAGE/.background"
cp -R MyNotch.app "$STAGE/"; ln -s /Applications "$STAGE/Applications"
cat > /tmp/mynotch-bg.swift <<'S'
import AppKit
let w = 600, h = 360
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w * 2, pixelsHigh: h * 2, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let c = NSGraphicsContext.current!.cgContext; c.scaleBy(x: 2, y: 2)
c.setFillColor(CGColor(gray: 0.1, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: w, height: h))
c.setStrokeColor(CGColor(gray: 1, alpha: 0.7)); c.setLineWidth(4); c.setLineCap(.round); c.setLineJoin(.round)
c.move(to: CGPoint(x: 245, y: 180)); c.addLine(to: CGPoint(x: 355, y: 180)); c.move(to: CGPoint(x: 335, y: 198)); c.addLine(to: CGPoint(x: 355, y: 180)); c.addLine(to: CGPoint(x: 335, y: 162)); c.strokePath()
let t = "Drag MyNotch to Applications" as NSString
t.draw(at: NSPoint(x: 190, y: 295), withAttributes: [.font: NSFont.systemFont(ofSize: 16, weight: .medium), .foregroundColor: NSColor(white: 1, alpha: 0.8)])
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
S
swift /tmp/mynotch-bg.swift "$STAGE/.background/bg.png"
rm -f "$V.dmg" /tmp/mynotch-rw.dmg
hdiutil create -quiet -srcfolder "$STAGE" -volname "$V" -fs HFS+ -format UDRW /tmp/mynotch-rw.dmg
DEV=$(hdiutil attach -readwrite -noverify -noautoopen /tmp/mynotch-rw.dmg | grep -E '^/dev/' | head -1 | awk '{print $1}')
sleep 2
osascript <<A || echo "Finder layout skipped (no automation permission); the DMG still works, icons just are not pre-arranged."
tell application "Finder"
  tell disk "$V"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 800, 480}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set background picture of opts to file ".background:bg.png"
    set position of item "MyNotch.app" of container window to {150, 180}
    set position of item "Applications" of container window to {450, 180}
    close
    open
    update without registering applications
    delay 2
    close
  end tell
end tell
A
sync; hdiutil detach -quiet "$DEV"
hdiutil convert -quiet /tmp/mynotch-rw.dmg -format UDZO -o "$V.dmg"
rm -f /tmp/mynotch-rw.dmg; ls -la "$V.dmg"
