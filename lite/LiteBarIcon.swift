import AppKit

/// The menu bar icon: Lite's logo (the V with its listening dot, from scripts/render-lite-icon.swift) without the
/// black tile, so it sits in the bar like Apple's own icons. A template image: macOS colors it black or white
/// to match the menu bar. (2026-11-23: replaced the plain microphone.)
///  - ready: V + dot
///  - recording: V + a bigger dot
///  - off: faded V, no dot
enum LiteBarIcon {
    enum State { case ready, recording, off }

    static func image(_ state: State) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: true) { _ in   // y down, like the logo's 96 grid
            let s: CGFloat = 14 / 60                                   // the V is 60 units wide in the logo → 14 pt
            let ox = (size.width - 60 * s) / 2 - 18 * s
            let oy = (size.height - 44 * s) / 2 - 28 * s
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: ox + x * s, y: oy + y * s) }
            let v = NSBezierPath(); v.move(to: p(18, 28)); v.line(to: p(48, 72)); v.line(to: p(78, 28))
            v.lineWidth = 1.9; v.lineCapStyle = .round; v.lineJoinStyle = .round
            NSColor.black.withAlphaComponent(state == .off ? 0.35 : 1).setStroke()
            v.stroke()
            if state != .off {
                let c = p(48, 36), r: CGFloat = state == .recording ? 2.3 : 1.7
                NSColor.black.setFill()
                NSBezierPath(ovalIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)).fill()
            }
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = "Verbaline Lite"
        return img
    }
}
