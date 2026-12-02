import AppKit

/// The menu bar glyph: the app icon's pie chart as a template image, so macOS tints it for light,
/// dark and highlighted menu bars. Dimmed while paused; a dot when entries need a look.
enum MenuBarIcon {
    static func image(paused: Bool, needsReview: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.withAlphaComponent(paused ? 0.45 : 1).set()
            let line: CGFloat = 1.6

            // Outer ring
            let ring = NSBezierPath(ovalIn: NSRect(x: 1.3, y: 1.3, width: 15.4, height: 15.4))
            ring.lineWidth = line
            ring.stroke()

            // Inner pie: a circle with its top-right quarter lifted out
            let c = NSPoint(x: 8.6, y: 9.4), r: CGFloat = 3.6
            let pie = NSBezierPath()
            pie.move(to: c)
            pie.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 270, clockwise: false)
            pie.close()
            pie.lineWidth = 1.3
            pie.stroke()
            let slice = NSBezierPath()
            let sc = NSPoint(x: c.x + 1.1, y: c.y - 1.1)
            slice.move(to: sc)
            slice.appendArc(withCenter: sc, radius: r + 0.4, startAngle: 270, endAngle: 360, clockwise: false)
            slice.close()
            slice.fill()

            if needsReview {
                NSColor.black.set()
                NSBezierPath(ovalIn: NSRect(x: 12.2, y: 12.2, width: 5.4, height: 5.4)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
