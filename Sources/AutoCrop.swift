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

    /// The box around the detected edges, at a crop margin. A box without detected edges stays as it is.
    func fitted(_ margin: Double) -> CropBox {
        guard let edges else { return self }
        let unitsPerMM = Double(Bed.unitsPerInch) / 25.4
        var box = self
        box.angle = edges.angle
        if margin <= 0 {
            box.center = edges.pictureCenter
            box.size = edges.pictureSize.grown(by: margin * unitsPerMM)
        } else if margin < 1 {
            // Between the picture edge and the paper edge, move each side part of the way.
            box.center = CGPoint(x: edges.pictureCenter.x + (edges.paperCenter.x - edges.pictureCenter.x) * margin,
                                 y: edges.pictureCenter.y + (edges.paperCenter.y - edges.pictureCenter.y) * margin)
            box.size = CGSize(width: edges.pictureSize.width + (edges.paperSize.width - edges.pictureSize.width) * margin,
                              height: edges.pictureSize.height + (edges.paperSize.height - edges.pictureSize.height) * margin)
        } else {
            box.center = edges.paperCenter
            box.size = edges.paperSize.grown(by: (margin - 1) * unitsPerMM)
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

/// How close to the photo the app crops, on one scale.
/// From −1 to 0, the crop goes up to 1 mm inside the picture edge. At 0 it is on the picture edge.
/// From 0 to 1, it moves out to the paper edge. Above 1, each step adds 1 mm of page around the paper.
/// Without a white frame, the picture edge is the paper edge, so 0 and 1 give the same crop.
enum CropMargin {
    static let range = -1.0...6.0
    static let paperEdge = 1.0

    /// A short value for the slider. A negative value is inside the picture edge.
    /// A positive value is the page around the paper edge.
    /// From the picture edge to the paper edge the box moves by a part of the white frame.
    /// The frame width changes from photo to photo, so that part has no value in millimetres.
    static func label(_ margin: Double) -> String {
        switch margin {
        case ..<(-0.01): String(format: "−%.1f mm", -margin)
        case ...1.01: ""
        default: String(format: "+%.1f mm", margin - 1)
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
    static func detect(in preview: CGImage, margin: Double) throws -> [CropBox] {
        let rough = try detectRough(in: preview)
        guard let grey = GreyImage(preview) else { return rough }
        return rough.map { box in
            guard let result = EdgeFit.refine(box, in: grey) else { return box }
            var refined = box
            refined.edges = DetectedEdges(angle: result.picture.angle,
                                          paperCenter: result.paper.center, paperSize: result.paper.size,
                                          pictureCenter: result.picture.center, pictureSize: result.picture.size)
            return refined.fitted(margin)
        }
    }

    static func detectRough(in preview: CGImage) throws -> [CropBox] {
        // A photo can reach the edge of the scan area. Then one of its sides is the image border,
        // and Vision finds no rectangle. A dark frame around the preview gives that side an edge.
        let padding = max(8, preview.width / 40)
        guard let canvas = padded(preview, by: padding, clip: nil) else {
            return keepOuter(try rectangles(in: preview, frame: Frame(canvas: preview, inset: 0, preview: preview)).boxes)
        }
        let frame = Frame(canvas: canvas, inset: padding, preview: preview)
        var (boxes, observations) = try rectangles(in: canvas, frame: frame)
        // A photo can also lie over the edge of the album page, on the white lid.
        // Its white paper then has no edge against the lid. Paint everything outside the page dark
        // and look again. The photo then ends at the page edge.
        if let page = observations.first(where: { isPage(box(from: $0, in: frame)) }),
           let clipped = padded(preview, by: padding, clip: page) {
            boxes += try rectangles(in: clipped, frame: frame).boxes
        }
        return keepOuter(boxes)
    }

    private static func rectangles(in canvas: CGImage, frame: Frame) throws -> (boxes: [CropBox], observations: [VNRectangleObservation]) {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.2
        request.maximumAspectRatio = 1
        request.minimumSize = 0.08
        request.maximumObservations = 0
        request.quadratureTolerance = 12
        request.minimumConfidence = 0.5
        try VNImageRequestHandler(cgImage: canvas).perform([request])
        let observations = request.results ?? []
        return (observations.map { box(from: $0, in: frame) }, observations)
    }

    /// True for a box of album page size: too big for a photo, but not the whole bed.
    private static func isPage(_ box: CropBox) -> Bool {
        let ratio = area(box) / Double(Bed.width * Bed.height)
        return ratio > 0.6 && ratio < 0.97
    }

    /// The preview with a dark frame around it. With a clip, only the part inside the clip shows.
    private static func padded(_ image: CGImage, by padding: Int, clip: VNRectangleObservation?) -> CGImage? {
        let width = image.width + 2 * padding
        let height = image.height + 2 * padding
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(gray: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        if let clip {
            // Vision and Core Graphics both put the origin at the bottom left.
            let corners = [clip.topLeft, clip.topRight, clip.bottomRight, clip.bottomLeft]
                .map { CGPoint(x: $0.x * Double(width), y: $0.y * Double(height)) }
            context.addLines(between: corners)
            context.closePath()
            context.clip()
        }
        context.draw(image, in: CGRect(x: padding, y: padding, width: image.width, height: image.height))
        return context.makeImage()
    }

    /// The image that Vision saw: the preview with an inset of dark frame on each side.
    struct Frame {
        var canvas: CGImage
        var inset: Int
        var preview: CGImage
    }

    /// Vision gives normalised corners in the canvas, with the origin at the bottom left.
    static func box(from observation: VNRectangleObservation, in frame: Frame) -> CropBox {
        func bed(_ point: CGPoint) -> CGPoint {
            let x = point.x * Double(frame.canvas.width) - Double(frame.inset)
            let y = (1 - point.y) * Double(frame.canvas.height) - Double(frame.inset)
            return CGPoint(x: x / Double(frame.preview.width) * Double(Bed.width),
                           y: y / Double(frame.preview.height) * Double(Bed.height))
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
    /// each box around a group of photos, and each box that lies inside a bigger box.
    static func keepOuter(_ boxes: [CropBox]) -> [CropBox] {
        let bedArea = Double(Bed.width * Bed.height)
        let candidates = boxes.filter { area($0) < bedArea * 0.6 }
        let whole = candidates.filter { box in !candidates.contains { crosses($0, box) } }
        let sorted = whole
            .filter { !isGroup($0, among: whole) }
            .sorted { area($0) > area($1) }
        var kept: [CropBox] = []
        for box in sorted where !kept.contains(where: { contains($0, box.center) }) {
            kept.append(box)
        }
        return kept.sorted { ($0.center.y, $0.center.x) < ($1.center.y, $1.center.x) }
    }

    /// True when the box holds two or more separate smaller boxes that fill most of it.
    /// Then the box is a group of photos, for example photos close together on a page, and not one photo.
    /// A photo with a white frame holds only one smaller box: its picture.
    /// Vision can also find a window or a door in a photo. Such parts fill only a small part of the photo.
    static func isGroup(_ box: CropBox, among boxes: [CropBox]) -> Bool {
        let inner = boxes
            .filter { area($0) < area(box) * 0.7 && contains(box, $0.center) }
            .sorted { area($0) > area($1) }
        // Both Vision passes can find the same photo, and a photo can hold its own picture box.
        // A box whose centre lies in a box already counted is the same photo. Count each photo once.
        var separate: [CropBox] = []
        for candidate in inner where !separate.contains(where: { contains($0, candidate.center) }) {
            separate.append(candidate)
        }
        let filled = separate.reduce(0) { $0 + area($1) } / area(box)
        return separate.count >= 2 && filled > 0.6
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
