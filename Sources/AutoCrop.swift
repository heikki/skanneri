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
    /// Vision often misses a photo in one copy of the preview and finds it in a copy with another size.
    /// So the detection runs on copies of several sizes. A photo must be found in two copies or more.
    /// Of the boxes of one photo, the detection keeps the box that agrees best with the others.
    static func detect(in preview: CGImage, margin: Double) throws -> [CropBox] {
        var runs = [Result<[CropBox], Error>](repeating: .success([]), count: visionScales.count)
        runs.withUnsafeMutableBufferPointer { results in
            let buffer = results
            DispatchQueue.concurrentPerform(iterations: visionScales.count) { index in
                buffer[index] = Result { try detectOnce(in: preview, margin: margin, scale: visionScales[index]) }
            }
        }
        let all = try runs.flatMap { try $0.get() }
        var used = Set<UUID>()
        var photos: [CropBox] = []
        for box in all where !used.contains(box.id) {
            // The boxes of the same photo each hold the centre of the other.
            let same = all.filter { !used.contains($0.id) && contains($0, box.center) && contains(box, $0.center) }
            used.formUnion(same.map(\.id))
            guard same.count >= minimumVotes else { continue }
            func disagreement(_ candidate: CropBox) -> Double {
                same.reduce(0) { $0 + cornerDistance(candidate, $1) }
            }
            photos.append(same.min { disagreement($0) < disagreement($1) }!)
        }
        // Photos do not lie inside each other. Two photos can overlap only a little at an edge.
        // Drop each box that lies for the most part in a bigger box.
        var kept: [CropBox] = []
        for photo in photos.sorted(by: { area($0) > area($1) })
        where !kept.contains(where: { insideShare(of: photo, in: $0) > maximumOverlap }) {
            kept.append(photo)
        }
        return kept.sorted { ($0.center.y, $0.center.x) < ($1.center.y, $1.center.x) }
    }

    /// The largest part of a photo that another photo can cover.
    static let maximumOverlap = 0.3

    /// The part of the box that lies in the other box, from 0 to 1. It counts points on a grid over the box.
    static func insideShare(of box: CropBox, in other: CropBox) -> Double {
        let radians = box.angle * .pi / 180
        let steps = 10
        var inside = 0
        for i in 0..<steps {
            for j in 0..<steps {
                let x = (Double(i) + 0.5) / Double(steps) * box.size.width - box.size.width / 2
                let y = (Double(j) + 0.5) / Double(steps) * box.size.height - box.size.height / 2
                let point = CGPoint(x: box.center.x + x * cos(radians) - y * sin(radians),
                                    y: box.center.y + x * sin(radians) + y * cos(radians))
                if contains(other, point) { inside += 1 }
            }
        }
        return Double(inside) / Double(steps * steps)
    }

    // MARK: One photo at a point

    /// Finds the photo at a point that the user chose, for example a photo that the detection missed.
    /// The candidates are the boxes that Vision finds around the point, and the box that `ridgeBox` finds.
    /// The edge fit refines each candidate. The biggest box that holds the point wins.
    /// It must not cover a photo in `others`.
    static func detect(at point: CGPoint, in preview: CGImage, margin: Double, avoiding others: [CropBox]) throws -> CropBox? {
        guard let grey = GreyImage(preview) else { return nil }
        var candidates: [CropBox] = []
        let padding = max(8, preview.width / 40)
        if let canvas = padded(preview, by: padding, clip: nil) {
            let frame = Frame(canvas: canvas, inset: padding, preview: preview)
            for scale in visionScales {
                candidates += try rectangles(in: canvas, frame: frame, scale: scale).boxes
            }
        }
        if let ridge = ridgeBox(at: point, in: grey, avoiding: others) { candidates.append(ridge) }
        let bedArea = Double(Bed.width * Bed.height)
        let photos = candidates.compactMap { candidate -> CropBox? in
            guard contains(candidate, point), area(candidate) < bedArea * 0.6 else { return nil }
            var box = candidate
            if let result = EdgeFit.refine(candidate, in: grey) {
                box.edges = DetectedEdges(angle: result.picture.angle,
                                          paperCenter: result.paper.center, paperSize: result.paper.size,
                                          pictureCenter: result.picture.center, pictureSize: result.picture.size)
                box = box.fitted(margin)
            }
            guard contains(box, point), min(box.size.width, box.size.height) > 20 * Double(Bed.unitsPerInch) / 25.4,
                  !others.contains(where: { insideShare(of: $0, in: box) > maximumOverlap || insideShare(of: box, in: $0) > maximumOverlap })
            else { return nil }
            return box
        }
        // Vision finds a photo with a clear edge in several copies, and the edge fit brings these boxes together.
        // So the box that agrees with the most other boxes wins. Between boxes with as many votes, the biggest wins.
        let unitsPerMM = Double(Bed.unitsPerInch) / 25.4
        func votes(_ box: CropBox) -> Int {
            photos.filter { cornerDistance($0, box) < 3 * unitsPerMM }.count
        }
        return photos.max { (votes($0), area($0)) < (votes($1), area($1)) }
    }

    /// Fits a box that the user placed roughly onto the photo under it: its edges, its angle and its size.
    /// First the search at the point looks for the photo. Its result counts if it is the same photo as the rough box:
    /// each box holds the centre of the other. Else the edge fit looks for the edges near the sides of the rough box.
    /// Nil if neither finds the photo.
    static func refit(_ rough: CropBox, at point: CGPoint, in preview: CGImage, margin: Double,
                      avoiding others: [CropBox]) throws -> CropBox? {
        var plain = rough
        plain.edges = nil
        if let found = try detect(at: point, in: preview, margin: margin, avoiding: others),
           contains(found, plain.center), contains(plain, found.center) {
            var box = found
            box.id = rough.id
            return box
        }
        guard let grey = GreyImage(preview), let result = EdgeFit.refine(plain, in: grey) else { return nil }
        var box = plain
        box.edges = DetectedEdges(angle: result.picture.angle,
                                  paperCenter: result.paper.center, paperSize: result.paper.size,
                                  pictureCenter: result.picture.center, pictureSize: result.picture.size)
        return box.fitted(margin)
    }

    /// A rough box around the point, from the straight edges near it, for a photo that Vision does not find.
    /// The edge of a photo is a straight line, so it changes the brightness along its whole length.
    /// The things in a picture seldom do. So the test uses the median of the step along a line, not its mean.
    /// First it finds the lines with a clear median step in each of the four directions from the point.
    /// Then it tries each box with sides on these lines. Each side must show the step along its whole length.
    /// The box whose weakest side is the strongest wins.
    static func ridgeBox(at point: CGPoint, in grey: GreyImage, avoiding others: [CropBox] = []) -> CropBox? {
        let scale = Double(grey.width) / Double(Bed.width)
        let pixelsPerMM = Double(Bed.unitsPerInch) / 25.4 * scale
        let center = CGPoint(x: point.x * scale, y: point.y * scale)
        let width = Double(grey.width)
        let height = Double(grey.height)

        /// The median step across a line from `from` to `to`, in the middle 80 % of its length.
        /// The line is cut in three parts. Each part can move up to 2 mm across, so that a small tilt does no harm.
        /// The result is the weakest part.
        func strength(from: CGPoint, to: CGPoint) -> Float {
            let length = hypot(to.x - from.x, to.y - from.y)
            guard length > 2 else { return 0 }
            let ux = (to.x - from.x) / length
            let uy = (to.y - from.y) / length
            // The normal of the line.
            let nx = -uy
            let ny = ux
            var weakest: Float = .infinity
            for part in 0..<3 {
                let start = length * (0.1 + 0.8 * Double(part) / 3)
                let end = length * (0.1 + 0.8 * Double(part + 1) / 3)
                var best: Float = 0
                for shift in stride(from: -2 * pixelsPerMM, through: 2 * pixelsPerMM, by: 0.5) {
                    var steps: [Float] = []
                    for along in stride(from: start, through: end, by: 1) {
                        let x = from.x + ux * along + nx * shift
                        let y = from.y + uy * along + ny * shift
                        steps.append(abs(grey.value(CGPoint(x: x - nx, y: y - ny)) - grey.value(CGPoint(x: x + nx, y: y + ny))))
                    }
                    steps.sort()
                    best = max(best, steps.isEmpty ? 0 : steps[steps.count / 2])
                }
                weakest = min(weakest, best)
            }
            return weakest
        }

        /// The distances of the nearest lines with a clear median step in one direction.
        /// The search stops at another photo, at the image border or at `ridgeReachMM`. A border or a photo counts as a line too.
        func lines(_ dx: Double, _ dy: Double) -> [Double] {
            let half = ridgeLengthMM / 2 * pixelsPerMM
            var profile: [(distance: Double, step: Float)] = []
            var distance = 3 * pixelsPerMM
            var border: Double?
            while distance < ridgeReachMM * pixelsPerMM {
                let x = center.x + dx * distance
                let y = center.y + dy * distance
                // The photo ends before another photo, and the scan area ends at the image border.
                let bed = CGPoint(x: x / scale, y: y / scale)
                guard x > 1, y > 1, x < width - 1, y < height - 1, !others.contains(where: { contains($0, bed) }) else {
                    border = distance
                    break
                }
                var steps: [Float] = []
                for along in stride(from: -half, through: half, by: 1) {
                    let px = x - dy * along
                    let py = y + dx * along
                    steps.append(abs(grey.value(CGPoint(x: px - dx, y: py - dy)) - grey.value(CGPoint(x: px + dx, y: py + dy))))
                }
                steps.sort()
                profile.append((distance, steps[steps.count / 2]))
                distance += 0.5
            }
            // A peak is the strongest step within 2 mm on both sides of it.
            let window = Int(4 * pixelsPerMM)
            let peaks = profile.indices.filter { index in
                let near = profile[max(0, index - window)...min(profile.count - 1, index + window)]
                return profile[index].step >= ridgeMinimum
                    && near.allSatisfy { $0.step <= profile[index].step }
                    && profile[max(0, index - window)..<index].allSatisfy { $0.step < profile[index].step }
            }
            let nearest = peaks.prefix(ridgeLines).map { profile[$0].distance }
            return nearest + (border.map { [$0] } ?? [])
        }

        let lefts = lines(-1, 0)
        let rights = lines(1, 0)
        let tops = lines(0, -1)
        let bottoms = lines(0, 1)
        var boxes: [(box: CropBox, score: Float)] = []
        var bestScore: Float = 0
        for left in lefts {
            for right in rights {
                for top in tops {
                    for bottom in bottoms {
                        let minX = max(center.x - left, 0)
                        let maxX = min(center.x + right, width)
                        let minY = max(center.y - top, 0)
                        let maxY = min(center.y + bottom, height)
                        let corners = [CGPoint(x: minX, y: minY), CGPoint(x: maxX, y: minY),
                                       CGPoint(x: maxX, y: maxY), CGPoint(x: minX, y: maxY)]
                        // A side on the image border needs no step: the photo goes on past the scan area.
                        let onBorder = [minY <= 1, maxX >= width - 1, maxY >= height - 1, minX <= 1]
                        let candidate = CropBox(center: CGPoint(x: (minX + maxX) / 2 / scale, y: (minY + maxY) / 2 / scale),
                                                size: CGSize(width: (maxX - minX) / scale, height: (maxY - minY) / scale))
                        guard !others.contains(where: { insideShare(of: $0, in: candidate) > 0.05 || insideShare(of: candidate, in: $0) > 0.05 })
                        else { continue }
                        var score = Float.infinity
                        for index in 0..<4 where !onBorder[index] {
                            score = min(score, strength(from: corners[index], to: corners[(index + 1) % 4]))
                            if score < bestScore * ridgeTie { break }
                        }
                        guard score.isFinite, score >= bestScore * ridgeTie else { continue }
                        boxes.append((candidate, score))
                        bestScore = max(bestScore, score)
                    }
                }
            }
        }
        // A line inside the page, for example a groove, can make a side as strong as the true edge.
        // Of the boxes nearly as strong as the strongest box, the smallest wins.
        return boxes.filter { $0.score >= max(ridgeMinimum, bestScore * ridgeTie) }.min { area($0.box) < area($1.box) }?.box
    }

    /// The length of the line that looks for edges from the point, in millimetres.
    static let ridgeLengthMM = 24.0
    /// The number of lines that the box test tries in each direction, without the image border.
    static let ridgeLines = 10
    /// How far from the point the test looks for lines, in millimetres.
    static let ridgeReachMM = 200.0
    /// The smallest median step of an edge, on a scale from 0 to 1.
    static let ridgeMinimum: Float = 0.02
    /// A box whose weakest side has this part of the strength of the strongest box is nearly as strong.
    static let ridgeTie: Float = 0.8

    /// The sizes of the preview copies that Vision looks at, as parts of the preview size.
    static let visionScales = [0.75, 0.9, 1, 1.25, 1.5, 2]
    /// The number of copies that must find a photo.
    static let minimumVotes = 2

    /// The largest distance between matching corners of two boxes, in 1/1200 inch.
    static func cornerDistance(_ a: CropBox, _ b: CropBox) -> Double {
        zip(a.corners, b.corners).map { hypot($0.x - $1.x, $0.y - $1.y) }.max()!
    }

    /// One detection, with Vision on a copy of the preview at the given scale.
    static func detectOnce(in preview: CGImage, margin: Double, scale: Double) throws -> [CropBox] {
        let rough = try detectRough(in: preview, scale: scale)
        guard let grey = GreyImage(preview) else { return rough }
        let refined = rough.map { box -> (box: CropBox, grown: Bool) in
            guard let result = EdgeFit.refine(box, in: grey) else { return (box, false) }
            var refined = box
            refined.edges = DetectedEdges(angle: result.picture.angle,
                                          paperCenter: result.paper.center, paperSize: result.paper.size,
                                          pictureCenter: result.picture.center, pictureSize: result.picture.size)
            return (refined.fitted(margin), result.grown)
        }
        // A grown box can cover another box of the same photo. Drop the box whose centre lies in a bigger grown box.
        return refined.filter { candidate in
            !refined.contains { other in
                other.grown && other.box.id != candidate.box.id && area(other.box) > area(candidate.box)
                    && contains(other.box, candidate.box.center)
            }
        }.map(\.box)
    }

    static func detectRough(in preview: CGImage, scale: Double = 1) throws -> [CropBox] {
        // A photo can reach the edge of the scan area. Then one of its sides is the image border,
        // and Vision finds no rectangle. A dark frame around the preview gives that side an edge.
        let padding = max(8, preview.width / 40)
        // The grey image is made only when a box needs the seam test or the split. Most pages need neither.
        var grey: GreyImage?
        let seam = { (from: CGPoint, to: CGPoint) -> Bool in
            if grey == nil { grey = GreyImage(preview) }
            guard let grey else { return false }
            return isSeam(from: from, to: to, in: grey, scale: Double(preview.width) / Double(Bed.width))
        }
        guard let canvas = padded(preview, by: padding, clip: nil) else {
            return keepOuter(try rectangles(in: preview, frame: Frame(canvas: preview, inset: 0, preview: preview), scale: scale).boxes, seam: seam)
        }
        let frame = Frame(canvas: canvas, inset: padding, preview: preview)
        var (boxes, observations) = try rectangles(in: canvas, frame: frame, scale: scale)
        // A photo can also lie over the edge of the album page, on the white lid.
        // Its white paper then has no edge against the lid. Paint everything outside the page dark
        // and look again. The photo then ends at the page edge.
        if let page = observations.first(where: { isPage(box(from: $0, in: frame)) }),
           let clipped = padded(preview, by: padding, clip: page) {
            boxes += try rectangles(in: clipped, frame: frame, scale: scale).boxes
        }
        return keepOuter(boxes, seam: seam).flatMap { box -> [CropBox] in
            guard isTooLong(box) else { return [box] }
            if grey == nil { grey = GreyImage(preview) }
            guard let grey else { return [box] }
            return split(box, in: grey, scale: Double(preview.width) / Double(Bed.width)) ?? [box]
        }
    }

    /// The longest side of a photo is seldom more than this times its shortest side.
    static let longestRatio = 1.9

    static func isTooLong(_ box: CropBox) -> Bool {
        max(box.size.width, box.size.height) > min(box.size.width, box.size.height) * longestRatio
    }

    /// Two photos that touch end to end can give one long box around both, and no box for either photo.
    /// A box that is too long for one photo is cut in two at the seam: the light borders of the two photos.
    static func split(_ box: CropBox, in grey: GreyImage, scale: Double) -> [CropBox]? {
        guard isTooLong(box) else { return nil }
        let alongX = box.size.width > box.size.height
        let length = max(box.size.width, box.size.height)
        let across = min(box.size.width, box.size.height)
        let c = cos(box.angle * .pi / 180)
        let s = sin(box.angle * .pi / 180)
        func bed(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: box.center.x + x * c - y * s, y: box.center.y + x * s + y * c)
        }
        let unitsPerMM = Double(Bed.unitsPerInch) / 25.4
        // Look for the seam in the middle part of the box, at each millimetre. Keep the strongest seam.
        var best: (cut: Double, contrast: Double)?
        for cut in stride(from: -0.2 * length, through: 0.2 * length, by: unitsPerMM) {
            let ends = alongX ? (bed(cut, -across / 2), bed(cut, across / 2)) : (bed(-across / 2, cut), bed(across / 2, cut))
            let contrast = stripeContrast(from: ends.0, to: ends.1, in: grey, scale: scale, reach: 0.5 * unitsPerMM)
            if contrast > seamContrast, contrast > best?.contrast ?? 0 { best = (cut, contrast) }
        }
        guard let cut = best?.cut else { return nil }
        return [(-length / 2, cut), (cut, length / 2)].map { start, end in
            var part = box
            part.id = UUID()
            let middle = (start + end) / 2
            part.center = alongX ? bed(middle, 0) : bed(0, middle)
            part.size = alongX ? CGSize(width: end - start, height: across) : CGSize(width: across, height: end - start)
            return part
        }
    }

    /// The rectangles that Vision finds in a copy of the canvas at the given scale.
    /// Vision gives normalised corners, so the scale does not change the frame.
    private static func rectangles(in canvas: CGImage, frame: Frame, scale: Double) throws -> (boxes: [CropBox], observations: [VNRectangleObservation]) {
        guard scale != 1, let copy = scaled(canvas, by: scale) else { return try rectangles(in: canvas, frame: frame) }
        return try rectangles(in: copy, frame: frame)
    }

    /// A copy of the image, made larger or smaller by the factor.
    private static func scaled(_ image: CGImage, by factor: Double) -> CGImage? {
        let width = Int((Double(image.width) * factor).rounded())
        let height = Int((Double(image.height) * factor).rounded())
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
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
    /// `seam` tells if a line between two bed points is the joint of two photos that touch.
    static func keepOuter(_ boxes: [CropBox], seam: ((CGPoint, CGPoint) -> Bool)? = nil) -> [CropBox] {
        let bedArea = Double(Bed.width * Bed.height)
        let candidates = boxes.filter { area($0) < bedArea * 0.6 }
        let whole = candidates.filter { box in !candidates.contains { crosses($0, box) } }
        let sorted = whole
            .filter { !isGroup($0, among: whole) }
            .map { box in seam.flatMap { rest(of: box, among: whole, seam: $0) } ?? box }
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

    /// Two photos that touch can give one box around both, and a box for only one of them.
    /// Then this returns the part of the big box beside the small one: the box of the other photo.
    /// The small box must fill the big box across and start at one end of it.
    /// The line between the two parts must also be a seam: the light borders of two photos side by side.
    /// A dark area in a single photo can give the same boxes, but it has no seam.
    static func rest(of box: CropBox, among boxes: [CropBox], seam: (CGPoint, CGPoint) -> Bool) -> CropBox? {
        let inner = boxes.filter { area($0) < area(box) * 0.7 && contains(box, $0.center) }
        var separate: [CropBox] = []
        for candidate in inner.sorted(by: { area($0) > area($1) })
        where !separate.contains(where: { contains($0, candidate.center) }) {
            separate.append(candidate)
        }
        guard separate.count == 1, let part = separate.first else { return nil }
        // Work in the frame of the big box.
        let c = cos(box.angle * .pi / 180)
        let s = sin(box.angle * .pi / 180)
        let dx = part.center.x - box.center.x
        let dy = part.center.y - box.center.y
        let local = CGPoint(x: dx * c + dy * s, y: -dx * s + dy * c)
        func bed(_ x: Double, _ y: Double) -> CGPoint {
            CGPoint(x: box.center.x + x * c - y * s, y: box.center.y + x * s + y * c)
        }
        let tolerance = 0.12
        // The photos lie side by side (along x) or one above the other (along y).
        for alongX in [true, false] {
            let length = alongX ? box.size.width : box.size.height
            let across = alongX ? box.size.height : box.size.width
            let partLength = alongX ? part.size.width : part.size.height
            let partAcross = alongX ? part.size.height : part.size.width
            let offset = alongX ? local.x : local.y
            guard partAcross > across * (1 - tolerance) else { continue }
            let partStart = offset - partLength / 2
            let partEnd = offset + partLength / 2
            let cut: Double
            if abs(partStart + length / 2) < length * tolerance / 2 {
                cut = partEnd
            } else if abs(length / 2 - partEnd) < length * tolerance / 2 {
                cut = partStart
            } else {
                continue
            }
            let restLength = length / 2 - abs(cut)
            guard restLength > length * 0.3 else { continue }
            let ends = alongX ? (bed(cut, -across / 2), bed(cut, across / 2)) : (bed(-across / 2, cut), bed(across / 2, cut))
            guard seam(ends.0, ends.1) else { continue }
            let restCenter = cut > 0 ? (cut + length / 2) / 2 : (cut - length / 2) / 2
            var rest = box
            rest.id = UUID()
            rest.center = alongX ? bed(restCenter, 0) : bed(0, restCenter)
            rest.size = alongX ? CGSize(width: restLength, height: box.size.height) : CGSize(width: box.size.width, height: restLength)
            return rest
        }
        return nil
    }

    /// True when the line between two bed points is a light stripe: brighter than the image on both sides of it.
    /// The line is the expected joint. The stripe can lie up to 3 mm from it.
    static func isSeam(from: CGPoint, to: CGPoint, in grey: GreyImage, scale: Double) -> Bool {
        stripeContrast(from: from, to: to, in: grey, scale: scale, reach: 3 * Double(Bed.unitsPerInch) / 25.4) > seamContrast
    }

    /// How much brighter than the image on both sides of it the brightest line near the given line is.
    /// The brightest line can lie up to `reach` from the given line, in 1/1200 inch.
    static func stripeContrast(from: CGPoint, to: CGPoint, in grey: GreyImage, scale: Double, reach: Double) -> Double {
        let length = hypot(to.x - from.x, to.y - from.y)
        guard length > 0 else { return 0 }
        // The unit normal of the line, in bed units.
        let normal = CGPoint(x: -(to.y - from.y) / length, y: (to.x - from.x) / length)
        // The mean brightness of a line parallel to the joint, over the middle 80 % of its length.
        func mean(at offset: Double) -> Double {
            var sum = 0.0
            let samples = 40
            for index in 0..<samples {
                let t = 0.1 + 0.8 * Double(index) / Double(samples - 1)
                let x = (from.x + (to.x - from.x) * t + normal.x * offset) * scale
                let y = (from.y + (to.y - from.y) * t + normal.y * offset) * scale
                sum += Double(grey.value(CGPoint(x: x, y: y)))
            }
            return sum / Double(samples)
        }
        let unitsPerMM = Double(Bed.unitsPerInch) / 25.4
        let step = unitsPerMM / 2
        let stripe = stride(from: -reach, through: reach, by: step).map(mean).max() ?? 0
        let before = stride(from: -10 * unitsPerMM, through: -6 * unitsPerMM, by: step).map(mean)
        let after = stride(from: 6 * unitsPerMM, through: 10 * unitsPerMM, by: step).map(mean)
        let sides = max(before.reduce(0, +) / Double(before.count), after.reduce(0, +) / Double(after.count))
        return stripe - sides
    }

    /// How much brighter than both sides the joint of two photos must be, on a scale from 0 to 1.
    static let seamContrast = 0.1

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
