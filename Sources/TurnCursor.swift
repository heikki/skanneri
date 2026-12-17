import AppKit

extension NSCursor {
    /// The turn pointers, one for each step of 15 degrees.
    @MainActor private static var turnCursors: [Int: NSCursor] = [:]

    /// A pointer with a two-headed arc that bends around a corner. macOS has no public turn cursor.
    /// The arc faces the corner, so it turns with the side of the box where the pointer is.
    /// The angle is the direction from the center of the box to the corner, in radians, in view coordinates.
    @MainActor static func turn(toward angle: CGFloat) -> NSCursor {
        let step = Int((angle * 180 / .pi / 15).rounded())
        if let cursor = turnCursors[step] { return cursor }
        let size: CGFloat = 28
        // The arc is drawn for a corner up and to the right (-45 degrees), then turned to the corner.
        let turn = (CGFloat(step) * 15 + 45) * .pi / 180
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            let transform = NSAffineTransform()
            transform.translateX(by: size / 2, yBy: size / 2)
            transform.rotate(byRadians: turn)
            transform.concat()
            // The center of the arc is toward the box, down and to the left of the pointer.
            let center = CGPoint(x: -6, y: 6), radius: CGFloat = 11
            let start: CGFloat = -100, end: CGFloat = 10
            func point(_ degrees: CGFloat, _ r: CGFloat) -> CGPoint {
                let t = degrees * .pi / 180
                return CGPoint(x: center.x + r * cos(t), y: center.y + r * sin(t))
            }
            func arc() -> NSBezierPath {
                let path = NSBezierPath()
                path.appendArc(withCenter: center, radius: radius, startAngle: start + 15, endAngle: end - 15, clockwise: false)
                return path
            }
            func head(_ degrees: CGFloat, _ back: CGFloat) -> NSBezierPath {
                let path = NSBezierPath()
                path.move(to: point(degrees, radius))
                path.line(to: point(degrees + back, radius + 4.5))
                path.line(to: point(degrees + back, radius - 4.5))
                path.close()
                return path
            }
            let heads = [head(start, 22), head(end, -22)]
            // A white edge under a black arc keeps the pointer clear on dark and light photos.
            NSColor.white.set()
            let edge = arc()
            edge.lineWidth = 5
            edge.lineCapStyle = .round
            edge.stroke()
            for head in heads {
                head.lineWidth = 3
                head.lineJoinStyle = .round
                head.stroke()
                head.fill()
            }
            NSColor.black.set()
            let line = arc()
            line.lineWidth = 2
            line.stroke()
            for head in heads { head.fill() }
            return true
        }
        let cursor = NSCursor(image: image, hotSpot: NSPoint(x: size / 2, y: size / 2))
        turnCursors[step] = cursor
        return cursor
    }
}
