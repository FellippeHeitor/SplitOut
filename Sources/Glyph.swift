import AppKit

/// The app icon reduced to one color: a ring with three cables fanning out to solid dots.
enum Glyph {
    /// A template image, so it takes the color of the menu bar or text around it.
    static func image() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.set()
            let ring = NSPoint(x: 4, y: 9), ringRadius: CGFloat = 2.6
            let line: CGFloat = 1.5, dot: CGFloat = 2
            for y: CGFloat in [3, 9, 15] {
                let end = NSPoint(x: 15.2, y: y)
                let cable = NSBezierPath()
                cable.lineWidth = line
                cable.move(to: NSPoint(x: ring.x + ringRadius, y: ring.y))
                cable.curve(to: end, controlPoint1: NSPoint(x: 11, y: ring.y), controlPoint2: NSPoint(x: 9.2, y: y))
                cable.stroke()
                NSBezierPath(ovalIn: NSRect(x: end.x - dot, y: y - dot, width: 2 * dot, height: 2 * dot)).fill()
            }
            let circle = NSBezierPath(ovalIn: NSRect(x: ring.x - ringRadius, y: ring.y - ringRadius,
                                                     width: 2 * ringRadius, height: 2 * ringRadius))
            circle.lineWidth = 1.7
            circle.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "SplitOut"
        return image
    }
}
