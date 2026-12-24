// Draws the MyNotch app icon: a black tile with a circular dot matrix (the same Glyph Matrix used in the notch).
// Usage: swift tools/make-icon.swift Resources/AppIcon.icns
import AppKit
func render(_ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let s = CGFloat(px), ctx = NSGraphicsContext.current!.cgContext
    let tile = CGRect(x: s * 0.05, y: s * 0.05, width: s * 0.9, height: s * 0.9)
    let path = CGPath(roundedRect: tile, cornerWidth: s * 0.2, cornerHeight: s * 0.2, transform: nil)
    ctx.addPath(path); ctx.setFillColor(CGColor(gray: 0.03, alpha: 1)); ctx.fillPath()
    ctx.addPath(path); ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.14)); ctx.setLineWidth(max(1, s * 0.006)); ctx.strokePath()
    // notch pill at the top edge
    let pill = CGRect(x: s * 0.36, y: s * 0.855, width: s * 0.28, height: s * 0.045)
    ctx.addPath(CGPath(roundedRect: pill, cornerWidth: s * 0.0225, cornerHeight: s * 0.0225, transform: nil)); ctx.setFillColor(CGColor(gray: 1, alpha: 0.9)); ctx.fillPath()
    // circular dot matrix with a rotating-sweep fade
    let n = 17, c = CGFloat(n - 1) / 2, area = s * 0.58, pitch = area / CGFloat(n), ox = (s - area) / 2, oy = (s - area) / 2 - s * 0.035
    for r in 0..<n { for q in 0..<n {
        let dx = CGFloat(q) - c, dy = CGFloat(r) - c, dist = (dx * dx + dy * dy).squareRoot()
        guard dist <= c + 0.3 else { continue }
        var ang = atan2(Double(dy), Double(dx)) + .pi * 0.25; if ang < 0 { ang += 2 * .pi }
        let k = ang / (2 * .pi), a = 0.1 + 0.9 * pow(1 - k, 2.6)
        let d = pitch * 0.66
        ctx.setFillColor(CGColor(gray: 1, alpha: CGFloat(a)))
        ctx.fillEllipse(in: CGRect(x: ox + CGFloat(q) * pitch + (pitch - d) / 2, y: oy + CGFloat(r) * pitch + (pitch - d) / 2, width: d, height: d))
    } }
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}
let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "AppIcon.icns"
let dir = NSTemporaryDirectory() + "mynotch.iconset"
try? FileManager.default.removeItem(atPath: dir); try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! render(px).write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png"))
}
let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", dir, "-o", out]; try! p.run(); p.waitUntilExit()
