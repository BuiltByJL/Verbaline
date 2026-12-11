import Cocoa
// Verbaline Lite's app icon ("C", picked 2026-11-23): black tile, white V, one violet dot (Lite's listening dot).
// Same 96 grid as Verbaline's V, but slimmer, with one dot instead of three bars.
//   swiftc scripts/render-lite-icon.swift -o /tmp/r && /tmp/r out/LiteIcon.iconset && iconutil -c icns out/LiteIcon.iconset -o resources/LiteIcon.icns
func hex(_ h: UInt32) -> NSColor { NSColor(srgbRed: CGFloat(h >> 16 & 255)/255, green: CGFloat(h >> 8 & 255)/255, blue: CGFloat(h & 255)/255, alpha: 1) }
func icon(px: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(px), pixelsHigh: Int(px), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.translateBy(x: 0, y: px); ctx.scaleBy(x: 1, y: -1)          // y down, like the 96 grid
    let r = CGRect(x: 0, y: 0, width: px, height: px)
    let t = r.insetBy(dx: px * 0.098, dy: px * 0.098)
    hex(0x141414).setFill()
    NSBezierPath(roundedRect: t, xRadius: t.width * 0.2237, yRadius: t.width * 0.2237).fill()
    let s = t.width / 96
    func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: t.minX + x * s, y: t.minY + y * s) }
    let small = px <= 32                                              // a touch bolder so it survives 16-32 px
    let v = NSBezierPath(); v.move(to: p(18, 28)); v.line(to: p(48, 72)); v.line(to: p(78, 28))
    v.lineWidth = (small ? 9 : 7) * s; v.lineCapStyle = .round; v.lineJoinStyle = .round
    NSColor.white.setStroke(); v.stroke()
    let c = p(48, 36), rr = (small ? 7.5 : 6.5) * s
    hex(0x8B7CF6).setFill(); NSBezierPath(ovalIn: CGRect(x: c.x - rr, y: c.y - rr, width: 2 * rr, height: 2 * rr)).fill()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}
let dir = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
for (name, px) in [("16x16", 16), ("16x16@2x", 32), ("32x32", 32), ("32x32@2x", 64), ("128x128", 128),
                   ("128x128@2x", 256), ("256x256", 256), ("256x256@2x", 512), ("512x512", 512), ("512x512@2x", 1024)] {
    try! icon(px: CGFloat(px)).representation(using: .png, properties: [:])!.write(to: dir.appendingPathComponent("icon_\(name).png"))
}
