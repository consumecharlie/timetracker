import AppKit

/// The menu bar glyph: just the inner pie chart from the app icon (a circle with one quarter
/// lifted out), as a template image so macOS tints it for light, dark and highlighted menu bars.
/// Dimmed while paused; a dot when entries need a look.
enum MenuBarIcon {
    static func image(paused: Bool, needsReview: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.withAlphaComponent(paused ? 0.45 : 1).set()
            let line: CGFloat = 1.6

            // Three quarters of a circle
            let c = NSPoint(x: 8.2, y: 9.8), r: CGFloat = 6.2
            let pie = NSBezierPath()
            pie.move(to: c)
            pie.appendArc(withCenter: c, radius: r, startAngle: 0, endAngle: 270, clockwise: false)
            pie.close()
            pie.lineWidth = line
            pie.lineJoinStyle = .round
            pie.stroke()

            // The lifted quarter, up and to the right
            let sc = NSPoint(x: c.x + 1.7, y: c.y - 1.7)
            let slice = NSBezierPath()
            slice.move(to: sc)
            slice.appendArc(withCenter: sc, radius: r, startAngle: 270, endAngle: 360, clockwise: false)
            slice.close()
            slice.lineWidth = line
            slice.lineJoinStyle = .round
            slice.stroke()

            if needsReview {
                // Clear a little gap around the dot so it reads at menu bar size.
                NSGraphicsContext.current?.compositingOperation = .clear
                NSBezierPath(ovalIn: NSRect(x: 11.4, y: 11.4, width: 7, height: 7)).fill()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
                NSColor.black.set()
                NSBezierPath(ovalIn: NSRect(x: 12.6, y: 12.6, width: 4.6, height: 4.6)).fill()
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
