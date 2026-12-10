import CoreGraphics
import Foundation
import Vision

/// One photo on the bed: a rotated rectangle in 1/1200 inch from the top left corner.
struct CropBox: Identifiable, Equatable {
    var id = UUID()
    var center: CGPoint
    var size: CGSize
    /// The clockwise rotation of the photo on the bed, in degrees.
    var angle: Double = 0
    /// The edges that detection found. A box that the user drew or changed has none.
    var edges: DetectedEdges?

    /// The box around the detected edges, with the margin of the crop fit.
    /// A box without detected edges stays as it is.
    func fitted(_ fit: CropFit) -> CropBox {
        guard let edges else { return self }
        var box = self
        box.angle = edges.angle
        switch fit {
        case .picture:
            box.center = edges.pictureCenter
            box.size = edges.pictureSize.grown(by: -fit.marginUnits)
        case .paper, .loose:
            box.center = edges.paperCenter
            box.size = edges.paperSize.grown(by: fit.marginUnits)
        }
        return box
    }

    /// The corners in the order top left, top right, bottom right, bottom left.
    var corners: [CGPoint] {
        let radians = angle * .pi / 180
        let c = cos(radians)
        let s = sin(radians)
        let halfWidth = size.width / 2
        let halfHeight = size.height / 2
        return [(-halfWidth, -halfHeight), (halfWidth, -halfHeight), (halfWidth, halfHeight), (-halfWidth, halfHeight)].map { dx, dy in
            CGPoint(x: center.x + dx * c - dy * s, y: center.y + dx * s + dy * c)
        }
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

/// The paper edge and the picture edge of a photo. They have the same angle.
/// Without a white frame, the picture edge is the paper edge.
struct DetectedEdges: Equatable {
    var angle: Double
    var paperCenter: CGPoint
    var paperSize: CGSize
    var pictureCenter: CGPoint
    var pictureSize: CGSize
}

/// How close to the photo the app crops.
enum CropFit: String, CaseIterable, Identifiable {
    /// Only the picture, a little inside its edge, so that no frame or page shows.
    case picture
    /// The whole paper of the photo, with its white frame.
    case paper
    /// The paper and some page around it. The user can crop the file later.
    case loose

    var id: String { rawValue }

    var label: String {
        switch self {
        case .picture: "Pelkkä kuva"
        case .paper: "Paperi"
        case .loose: "Väljä"
        }
    }

    /// The margin on each side in 1/1200 inch. For the picture fit, the crop goes this far inside the edge.
    var marginUnits: Double {
        switch self {
        case .picture: 1.0 / 25.4 * Double(Bed.unitsPerInch)
        case .paper: 0
        case .loose: 3.0 / 25.4 * Double(Bed.unitsPerInch)
        }
    }
}

extension CGSize {
    /// The size with the margin added on each side. A negative margin makes the size smaller.
    func grown(by margin: Double) -> CGSize {
        CGSize(width: max(1, width + 2 * margin), height: max(1, height + 2 * margin))
    }
}

/// Finds the photos in a preview of the whole bed.
enum AutoCrop {
    /// Vision finds the rough box of each photo. The edge fit then finds its exact edges and angle.
    static func detect(in preview: CGImage, fit: CropFit) throws -> [CropBox] {
        let rough = try detectRough(in: preview)
        guard let grey = GreyImage(preview) else { return rough }
        return rough.map { box in
            guard let result = EdgeFit.refine(box, in: grey) else { return box }
            var refined = box
            refined.edges = DetectedEdges(angle: result.picture.angle,
                                          paperCenter: result.paper.center, paperSize: result.paper.size,
                                          pictureCenter: result.picture.center, pictureSize: result.picture.size)
            return refined.fitted(fit)
        }
    }

    static func detectRough(in preview: CGImage) throws -> [CropBox] {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.2
        request.maximumAspectRatio = 1
        request.minimumSize = 0.08
        request.maximumObservations = 0
        request.quadratureTolerance = 12
        request.minimumConfidence = 0.5
        try VNImageRequestHandler(cgImage: preview).perform([request])
        let boxes = (request.results ?? []).map(box(from:))
        return keepOuter(boxes)
    }

    /// Vision gives normalised corners with the origin at the bottom left.
    static func box(from observation: VNRectangleObservation) -> CropBox {
        func bed(_ point: CGPoint) -> CGPoint {
            CGPoint(x: point.x * Double(Bed.width), y: (1 - point.y) * Double(Bed.height))
        }
        let topLeft = bed(observation.topLeft)
        let topRight = bed(observation.topRight)
        let bottomRight = bed(observation.bottomRight)
        let bottomLeft = bed(observation.bottomLeft)
        let center = CGPoint(x: (topLeft.x + topRight.x + bottomRight.x + bottomLeft.x) / 4,
                             y: (topLeft.y + topRight.y + bottomRight.y + bottomLeft.y) / 4)
        let width = (distance(topLeft, topRight) + distance(bottomLeft, bottomRight)) / 2
        let height = (distance(topLeft, bottomLeft) + distance(topRight, bottomRight)) / 2
        let top = atan2(topRight.y - topLeft.y, topRight.x - topLeft.x)
        let bottom = atan2(bottomRight.y - bottomLeft.y, bottomRight.x - bottomLeft.x)
        let angle = (top + bottom) / 2 * 180 / .pi
        return CropBox(center: center, size: CGSize(width: width, height: height), angle: angle)
    }

    /// Drops the box of a whole album page, each box that another photo crosses,
    /// and each box that lies inside a bigger box.
    static func keepOuter(_ boxes: [CropBox]) -> [CropBox] {
        let bedArea = Double(Bed.width * Bed.height)
        let candidates = boxes.filter { area($0) < bedArea * 0.6 }
        let sorted = candidates
            .filter { box in !candidates.contains { crosses($0, box) } }
            .sorted { area($0) > area($1) }
        var kept: [CropBox] = []
        for box in sorted where !kept.contains(where: { contains($0, box.center) }) {
            kept.append(box)
        }
        return kept.sorted { ($0.center.y, $0.center.x) < ($1.center.y, $1.center.x) }
    }

    static func contains(_ box: CropBox, _ point: CGPoint) -> Bool {
        outside(box, point) <= 0
    }

    /// How far the point lies outside the box, in 1/1200 inch. A negative value means inside.
    static func outside(_ box: CropBox, _ point: CGPoint) -> Double {
        let radians = -box.angle * .pi / 180
        let dx = point.x - box.center.x
        let dy = point.y - box.center.y
        let x = dx * cos(radians) - dy * sin(radians)
        let y = dx * sin(radians) + dy * cos(radians)
        return max(abs(x) - box.size.width / 2, abs(y) - box.size.height / 2)
    }

    /// True if a smaller box of photo size has corners both inside and clearly outside the bigger box.
    /// A real photo is not crossed like that. A box around a group of photos often is.
    static func crosses(_ small: CropBox, _ big: CropBox) -> Bool {
        guard small.id != big.id, area(small) < area(big), area(small) > area(big) * 0.2 else { return false }
        let distances = small.corners.map { outside(big, $0) }
        return distances.contains { $0 <= 100 } && distances.contains { $0 > 300 }
    }

    private static func area(_ box: CropBox) -> Double {
        box.size.width * box.size.height
    }

    private static func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(b.x - a.x, b.y - a.y)
    }
}
