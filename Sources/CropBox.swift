import CoreGraphics
import Foundation

/// One photo on the bed: a rotated rectangle in 1/1200 inch from the top left corner.
struct CropBox: Identifiable, Equatable {
    var id = UUID()
    var center: CGPoint
    var size: CGSize
    /// The clockwise rotation of the photo on the bed, in degrees.
    var angle: Double = 0
    /// The edges that detection found. A box that the user drew or changed has none.
    var edges: DetectedEdges?

    /// The box around the detected edges, at a crop margin. A box without detected edges stays as it is.
    func fitted(_ margin: Double) -> CropBox {
        guard let edges else { return self }
        var box = self
        box.angle = edges.angle
        if margin <= 0 {
            box.center = edges.pictureCenter
            box.size = edges.pictureSize.grown(by: margin * Bed.unitsPerMM)
        } else if margin < 1 {
            // Between the picture edge and the paper edge, move each side part of the way.
            box.center = CGPoint(x: edges.pictureCenter.x + (edges.paperCenter.x - edges.pictureCenter.x) * margin,
                                 y: edges.pictureCenter.y + (edges.paperCenter.y - edges.pictureCenter.y) * margin)
            box.size = CGSize(width: edges.pictureSize.width + (edges.paperSize.width - edges.pictureSize.width) * margin,
                              height: edges.pictureSize.height + (edges.paperSize.height - edges.pictureSize.height) * margin)
        } else {
            box.center = edges.paperCenter
            box.size = edges.paperSize.grown(by: (margin - 1) * Bed.unitsPerMM)
        }
        return box
    }

    /// The frame of the box has its origin at the center, x along the width and y along the height.
    /// This gives the bed point of a point in that frame.
    func toBed(_ local: CGPoint) -> CGPoint {
        let radians = angle * .pi / 180
        let c = cos(radians)
        let s = sin(radians)
        return CGPoint(x: center.x + local.x * c - local.y * s, y: center.y + local.x * s + local.y * c)
    }

    /// The point of the bed in the frame of the box. See `toBed`.
    func toLocal(_ point: CGPoint) -> CGPoint {
        let radians = angle * .pi / 180
        let c = cos(radians)
        let s = sin(radians)
        let dx = point.x - center.x
        let dy = point.y - center.y
        return CGPoint(x: dx * c + dy * s, y: -dx * s + dy * c)
    }

    /// The corners in the order top left, top right, bottom right, bottom left.
    var corners: [CGPoint] {
        let halfWidth = size.width / 2
        let halfHeight = size.height / 2
        return [(-halfWidth, -halfHeight), (halfWidth, -halfHeight), (halfWidth, halfHeight), (-halfWidth, halfHeight)].map { dx, dy in
            toBed(CGPoint(x: dx, y: dy))
        }
    }

    var area: Double {
        size.width * size.height
    }

    /// How far the point lies outside the box, in 1/1200 inch. A negative value means inside.
    func distanceOutside(_ point: CGPoint) -> Double {
        let local = toLocal(point)
        return max(abs(local.x) - size.width / 2, abs(local.y) - size.height / 2)
    }

    func contains(_ point: CGPoint) -> Bool {
        distanceOutside(point) <= 0
    }

    /// The part of this box that lies in the other box, from 0 to 1. It counts points on a grid over this box.
    func share(inside other: CropBox) -> Double {
        let steps = 10
        var inside = 0
        for i in 0..<steps {
            for j in 0..<steps {
                let x = (Double(i) + 0.5) / Double(steps) * size.width - size.width / 2
                let y = (Double(j) + 0.5) / Double(steps) * size.height - size.height / 2
                if other.contains(toBed(CGPoint(x: x, y: y))) { inside += 1 }
            }
        }
        return Double(inside) / Double(steps * steps)
    }

    /// The largest distance between matching corners of the two boxes, in 1/1200 inch.
    func cornerDistance(to other: CropBox) -> Double {
        zip(corners, other.corners).map { $0.distance(to: $1) }.max()!
    }

    /// The smallest bed area that holds the rotated box.
    var bounds: BedRect {
        let points = corners
        let minX = points.map(\.x).min()!
        let maxX = points.map(\.x).max()!
        let minY = points.map(\.y).min()!
        let maxY = points.map(\.y).max()!
        return BedRect(x: Int(minX.rounded(.down)), y: Int(minY.rounded(.down)),
                       width: Int((maxX - minX).rounded(.up)), height: Int((maxY - minY).rounded(.up)))
    }
}

/// A side of a box, in the frame of the box. The raw value is the place of the side in a list of the four sides.
/// The corners of a box go in the same order, so a side runs from its own corner to the corner of the next side.
enum Side: Int, CaseIterable {
    case top, right, bottom, left

    /// The next side clockwise.
    var next: Side { Side(rawValue: (rawValue + 1) % 4)! }
    /// The next side counterclockwise.
    var previous: Side { Side(rawValue: (rawValue + 3) % 4)! }
    var opposite: Side { Side(rawValue: (rawValue + 2) % 4)! }
    /// True for the top and the bottom. They run along the width of the box.
    var isHorizontal: Bool { self == .top || self == .bottom }

    /// The outward direction of the side, in the frame of the box. Y goes down.
    var outward: CGVector {
        switch self {
        case .top: CGVector(dx: 0, dy: -1)
        case .right: CGVector(dx: 1, dy: 0)
        case .bottom: CGVector(dx: 0, dy: 1)
        case .left: CGVector(dx: -1, dy: 0)
        }
    }
}

extension Array {
    /// The value of a side in a list of four values, one for each side in the order of `Side`.
    subscript(side side: Side) -> Element {
        get { self[side.rawValue] }
        set { self[side.rawValue] = newValue }
    }
}

/// The paper edge and the picture edge of a photo. They have the same angle.
/// Without a white frame, the picture edge is the paper edge.
struct DetectedEdges: Equatable {
    var angle: Double
    var paperCenter: CGPoint
    var paperSize: CGSize
    var pictureCenter: CGPoint
    var pictureSize: CGSize
}

/// How close to the photo the app crops, on one scale.
/// From −1 to 0, the crop goes up to 1 mm inside the picture edge. At 0 it is on the picture edge.
/// From 0 to 1, it moves out to the paper edge. Above 1, each step adds 1 mm of page around the paper.
/// Without a white frame, the picture edge is the paper edge, so 0 and 1 give the same crop.
enum CropMargin {
    static let paperEdge = 1.0

    /// The crops that the settings offer. 0 is the picture edge, 1 the paper edge, and 3 is 2 mm of page around the paper.
    static let choices: [(value: Double, label: String, detail: String)] = [
        (0, "Kuvan reunaan", "Rajaus kulkee kuvan reunaa pitkin. Valkoinen kehys jää pois."),
        (paperEdge, "Paperin reunaan", "Rajaus kulkee paperin reunaa pitkin. Valkoinen kehys tulee mukaan."),
        (3, "Väljästi", "Paperin ympärille jää 2 mm albumin sivua."),
    ]

    /// The choice nearest to a margin. An earlier version saved any value from the slider.
    static func nearest(_ margin: Double) -> Double {
        choices.min { abs($0.value - margin) < abs($1.value - margin) }!.value
    }
}

extension CGPoint {
    func distance(to other: CGPoint) -> Double {
        hypot(other.x - x, other.y - y)
    }

    /// The point moved by the distance along the direction.
    func moved(_ direction: CGVector, by distance: Double) -> CGPoint {
        CGPoint(x: x + direction.dx * distance, y: y + direction.dy * distance)
    }
}

extension CGSize {
    /// The size with the margin added on each side. A negative margin makes the size smaller.
    func grown(by margin: Double) -> CGSize {
        CGSize(width: max(1, width + 2 * margin), height: max(1, height + 2 * margin))
    }
}
