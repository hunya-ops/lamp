import AppKit

@MainActor
enum LampGlyph {
    static let image: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            let transform = NSAffineTransform()
            transform.translateX(by: -0.2, yBy: -0.6)
            transform.concat()

            NSColor.black.set()

            let arm = NSBezierPath()
            arm.lineWidth = 1.6
            arm.lineCapStyle = .round
            arm.move(to: NSPoint(x: 14.3, y: 15.6))
            arm.line(to: NSPoint(x: 14.3, y: 6.9))
            arm.curve(to: NSPoint(x: 8.7, y: 4.4),
                      controlPoint1: NSPoint(x: 14.3, y: 2.3), controlPoint2: NSPoint(x: 10.6, y: 1.9))
            arm.stroke()

            let shade = NSBezierPath()
            shade.move(to: NSPoint(x: 3.1, y: 7.4))
            shade.curve(to: NSPoint(x: 8.9, y: 3.8),
                        controlPoint1: NSPoint(x: 4.7, y: 4.5), controlPoint2: NSPoint(x: 7.1, y: 2.8))
            shade.curve(to: NSPoint(x: 8.4, y: 10.7),
                        controlPoint1: NSPoint(x: 10.6, y: 4.8), controlPoint2: NSPoint(x: 10.3, y: 8.2))
            shade.close()
            shade.fill()

            NSBezierPath(roundedRect: NSRect(x: 10.3, y: 15.0, width: 7.0, height: 2.0),
                         xRadius: 1, yRadius: 1).fill()

            let light = NSBezierPath()
            light.lineWidth = 1.15
            light.lineCapStyle = .round
            light.move(to: NSPoint(x: 3.4, y: 10.3))
            light.line(to: NSPoint(x: 1.7, y: 12.7))
            light.move(to: NSPoint(x: 5.8, y: 12.0))
            light.line(to: NSPoint(x: 4.0, y: 14.4))
            light.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
