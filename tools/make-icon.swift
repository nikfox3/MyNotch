// Draws MyNotch app icon variants (original art). Usage: swift tools/make-icon.swift <variant 1-4> <out.icns | -> [preview.png]
import AppKit
typealias C = CGContext
func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(red: r, green: g, blue: b, alpha: a) }
func tilePath(_ s: CGFloat) -> CGPath { CGPath(roundedRect: CGRect(x: s * 0.05, y: s * 0.05, width: s * 0.9, height: s * 0.9), cornerWidth: s * 0.2, cornerHeight: s * 0.2, transform: nil) }
func tile(_ c: C, _ s: CGFloat, _ top: CGColor, _ bot: CGColor) {
    c.saveGState(); c.addPath(tilePath(s)); c.clip()
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top, bot] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: s * 0.95), end: CGPoint(x: 0, y: s * 0.05), options: [])
    c.restoreGState()
    c.addPath(tilePath(s)); c.setStrokeColor(rgb(0, 0, 0, 0.18)); c.setLineWidth(max(1, s * 0.004)); c.strokePath()
}
func shadowed(_ c: C, _ s: CGFloat, blur: CGFloat = 0.03, dy: CGFloat = -0.02, alpha: CGFloat = 0.35, _ draw: () -> Void) {
    c.saveGState(); c.setShadow(offset: CGSize(width: 0, height: s * dy), blur: s * blur, color: rgb(0, 0, 0, alpha)); draw(); c.restoreGState()
}
/// body hanging from the top edge of the tile, flat top, rounded bottom corners
func hang(_ s: CGFloat, w: CGFloat, h: CGFloat, r: CGFloat) -> CGPath {
    let top = s * 0.95, x = (s - w) / 2, p = CGMutablePath()
    p.move(to: CGPoint(x: x, y: top)); p.addLine(to: CGPoint(x: x, y: top - h + r))
    p.addArc(tangent1End: CGPoint(x: x, y: top - h), tangent2End: CGPoint(x: x + r, y: top - h), radius: r)
    p.addLine(to: CGPoint(x: x + w - r, y: top - h))
    p.addArc(tangent1End: CGPoint(x: x + w, y: top - h), tangent2End: CGPoint(x: x + w, y: top - h + r), radius: r)
    p.addLine(to: CGPoint(x: x + w, y: top)); p.closeSubpath(); return p
}
func fill(_ c: C, _ p: CGPath, _ col: CGColor) { c.addPath(p); c.setFillColor(col); c.fillPath() }
func oval(_ c: C, _ r: CGRect, _ col: CGColor) { c.setFillColor(col); c.fillEllipse(in: r) }
func eye(_ c: C, _ s: CGFloat, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, look: CGPoint, white: CGColor, pupil: CGColor) {
    oval(c, CGRect(x: s * (x - w / 2), y: s * (y - h / 2), width: s * w, height: s * h), white)
    let pw = w * 0.52, ph = h * 0.5
    oval(c, CGRect(x: s * (x - pw / 2 + look.x * w * 0.2), y: s * (y - ph / 2 + look.y * h * 0.2), width: s * pw, height: s * ph), pupil)
    oval(c, CGRect(x: s * (x - pw / 2 + look.x * w * 0.2 + pw * 0.15), y: s * (y - ph / 2 + look.y * h * 0.2 + ph * 0.5), width: s * pw * 0.3, height: s * ph * 0.3), rgb(1, 1, 1, 0.9))
}
func gloss(_ c: C, _ r: CGRect, radius: CGFloat) {
    c.saveGState(); c.addPath(CGPath(roundedRect: r, cornerWidth: radius, cornerHeight: radius, transform: nil)); c.clip()
    let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [rgb(1, 1, 1, 0.22), rgb(1, 1, 1, 0)] as CFArray, locations: [0, 1])!
    c.drawLinearGradient(g, start: CGPoint(x: 0, y: r.maxY), end: CGPoint(x: 0, y: r.midY), options: []); c.restoreGState()
}
// 1 Peeker: cream tile, black notch body with big curious eyes
func v1(_ c: C, _ s: CGFloat) {
    tile(c, s, rgb(0.98, 0.96, 0.92), rgb(0.88, 0.85, 0.8))
    let body = hang(s, w: s * 0.6, h: s * 0.5, r: s * 0.2)
    shadowed(c, s) { fill(c, body, rgb(0.06, 0.06, 0.07)) }
    c.saveGState(); c.addPath(body); c.clip(); gloss(c, CGRect(x: s * 0.2, y: s * 0.7, width: s * 0.6, height: s * 0.25), radius: 0); c.restoreGState()
    for x in [0.4, 0.6] as [CGFloat] { eye(c, s, x: x, y: 0.62, w: 0.15, h: 0.2, look: CGPoint(x: 0.7, y: 0.5), white: rgb(1, 1, 1), pupil: rgb(0.08, 0.08, 0.1)) }
    // small red status dot and a dim bar under the body
    oval(c, CGRect(x: s * 0.3, y: s * 0.2, width: s * 0.075, height: s * 0.075), rgb(0.9, 0.15, 0.15))
    fill(c, CGPath(roundedRect: CGRect(x: s * 0.41, y: s * 0.2, width: s * 0.3, height: s * 0.075), cornerWidth: s * 0.0375, cornerHeight: s * 0.0375, transform: nil), rgb(0, 0, 0, 0.18))
}
// 2 Wink: coral tile, glossy black pill with a dot-matrix eye and a wink
func v2(_ c: C, _ s: CGFloat) {
    tile(c, s, rgb(1, 0.5, 0.36), rgb(0.88, 0.25, 0.3))
    let pill = CGRect(x: s * 0.17, y: s * 0.38, width: s * 0.66, height: s * 0.26), pp = CGPath(roundedRect: pill, cornerWidth: s * 0.13, cornerHeight: s * 0.13, transform: nil)
    shadowed(c, s, blur: 0.04, dy: -0.03, alpha: 0.4) { fill(c, pp, rgb(0.05, 0.05, 0.06)) }
    gloss(c, pill, radius: s * 0.13)
    func dotEye(_ cx: CGFloat, _ lit: [[Int]]) {
        let pitch = s * 0.034
        for (r, row) in lit.enumerated() { for (q, v) in row.enumerated() where v == 1 {
            oval(c, CGRect(x: s * cx + CGFloat(q - 2) * pitch - pitch * 0.34, y: s * 0.51 - CGFloat(r - 2) * pitch - pitch * 0.34, width: pitch * 0.68, height: pitch * 0.68), rgb(1, 1, 1)) } }
    }
    dotEye(0.38, [[0, 1, 1, 1, 0], [1, 1, 1, 1, 1], [1, 1, 1, 1, 1], [1, 1, 1, 1, 1], [0, 1, 1, 1, 0]])
    dotEye(0.62, [[0, 0, 0, 0, 0], [0, 0, 0, 0, 0], [1, 1, 1, 1, 1], [0, 0, 0, 0, 0], [0, 0, 0, 0, 0]])
}
// 3 Equalizer face: mint tile, black notch body, eyes are music bars
func v3(_ c: C, _ s: CGFloat) {
    tile(c, s, rgb(0.55, 0.93, 0.8), rgb(0.12, 0.62, 0.62))
    let body = hang(s, w: s * 0.62, h: s * 0.56, r: s * 0.22)
    shadowed(c, s) { fill(c, body, rgb(0.05, 0.07, 0.08)) }
    c.saveGState(); c.addPath(body); c.clip(); gloss(c, CGRect(x: s * 0.2, y: s * 0.75, width: s * 0.6, height: s * 0.2), radius: 0); c.restoreGState()
    for (i, h) in [0.12, 0.26, 0.18, 0.3, 0.1].enumerated() {
        let x = s * (0.3 + CGFloat(i) * 0.1), hh = s * CGFloat(h), w = s * 0.055
        fill(c, CGPath(roundedRect: CGRect(x: x, y: s * 0.55 - hh / 2, width: w, height: hh), cornerWidth: w / 2, cornerHeight: w / 2, transform: nil), rgb(0.7, 1, 0.9))
    }
    oval(c, CGRect(x: s * 0.46, y: s * 0.12, width: s * 0.08, height: s * 0.08), rgb(0.05, 0.07, 0.08, 0.5))
}
// 4 Cyclops: graphite tile, one giant eye under a notch pill, red signal dot
func v4(_ c: C, _ s: CGFloat) {
    tile(c, s, rgb(0.2, 0.2, 0.23), rgb(0.05, 0.05, 0.07))
    let pill = CGRect(x: s * 0.31, y: s * 0.78, width: s * 0.38, height: s * 0.085)
    fill(c, CGPath(roundedRect: pill, cornerWidth: s * 0.0425, cornerHeight: s * 0.0425, transform: nil), rgb(0, 0, 0))
    c.setStrokeColor(rgb(1, 1, 1, 0.12)); c.setLineWidth(s * 0.004); c.addPath(CGPath(roundedRect: pill, cornerWidth: s * 0.0425, cornerHeight: s * 0.0425, transform: nil)); c.strokePath()
    shadowed(c, s, blur: 0.05, dy: -0.025, alpha: 0.6) { oval(c, CGRect(x: s * 0.22, y: s * 0.2, width: s * 0.56, height: s * 0.5), rgb(0.97, 0.97, 0.99)) }
    oval(c, CGRect(x: s * 0.4, y: s * 0.34, width: s * 0.26, height: s * 0.26), rgb(0.1, 0.1, 0.14))
    oval(c, CGRect(x: s * 0.455, y: s * 0.455, width: s * 0.07, height: s * 0.07), rgb(1, 1, 1, 0.9))
    oval(c, CGRect(x: s * 0.62, y: s * 0.68, width: s * 0.07, height: s * 0.07), rgb(0.9, 0.15, 0.15))
}
func render(_ v: Int, _ px: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    [v1, v2, v3, v4][v - 1](NSGraphicsContext.current!.cgContext, CGFloat(px))
    NSGraphicsContext.restoreGraphicsState(); return rep.representation(using: .png, properties: [:])!
}
let a = CommandLine.arguments, v = Int(a.count > 1 ? a[1] : "1") ?? 1, out = a.count > 2 ? a[2] : "AppIcon.icns"
if a.count > 3 { try! render(v, 512).write(to: URL(fileURLWithPath: a[3])) }
if out != "-" {
    let dir = NSTemporaryDirectory() + "mynotch.iconset"
    try? FileManager.default.removeItem(atPath: dir); try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128), ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] { try! render(v, px).write(to: URL(fileURLWithPath: "\(dir)/icon_\(name).png")) }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil"); p.arguments = ["-c", "icns", dir, "-o", out]; try! p.run(); p.waitUntilExit()
}
