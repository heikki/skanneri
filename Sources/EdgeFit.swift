import CoreGraphics
import Foundation

/// A grey copy of the preview. The edge fit samples it between pixels.
struct GreyImage {
    let width: Int
    let height: Int
    private let pixels: [Float]
    /// The brightness of the bare lid: a tenth of the image is brighter.
    /// The lid fills much of most previews. A darker preview has a darker lid.
    let lidLevel: Float

    init?(_ image: CGImage) {
        let width = image.width
        let height = image.height
        self.width = width
        self.height = height
        guard let bytes = Self.bytes(of: image) else { return nil }
        let pixels = bytes.map { Float($0) / 255 }
        self.pixels = pixels
        let sample = stride(from: 0, to: pixels.count, by: 5).map { pixels[$0] }.sorted()
        lidLevel = sample.isEmpty ? 1 : sample[sample.count * 9 / 10]
    }

    /// The image as 8-bit grey pixels, rows from the top.
    static func bytes(of image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? bytes : nil
    }

    /// The brightness from 0 to 1 at a point between pixels. The origin is the top left corner.
    func value(_ point: CGPoint) -> Float {
        pixels.withUnsafeBufferPointer { value(point, in: $0) }
    }

    /// The brightness at a point, read from the pixel buffer. The clamp keeps each read inside the buffer.
    @inline(__always)
    private func value(_ point: CGPoint, in pixels: UnsafeBufferPointer<Float>) -> Float {
        let x = min(max(point.x - 0.5, 0), Double(width - 1))
        let y = min(max(point.y - 0.5, 0), Double(height - 1))
        let x0 = Int(x)
        let y0 = Int(y)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let fx = Float(x - Double(x0))
        let fy = Float(y - Double(y0))
        let base = pixels.baseAddress!
        let top = base[y0 * width + x0] * (1 - fx) + base[y0 * width + x1] * fx
        let bottom = base[y1 * width + x0] * (1 - fx) + base[y1 * width + x1] * fx
        return top * (1 - fy) + bottom * fy
    }

    /// Preview pixels per bed unit.
    var scale: Double { Double(width) / Double(Bed.width) }
    var pixelsPerMM: Double { Bed.unitsPerMM * scale }

    /// The brightness at the offsets from a point along a direction.
    func profile(at base: CGPoint, along direction: CGVector, offsets: [Double]) -> [Float] {
        pixels.withUnsafeBufferPointer { pixels in
            // The same sum as CGPoint.moved, written here so that the compiler can inline it.
            offsets.map { value(CGPoint(x: base.x + direction.dx * $0, y: base.y + direction.dy * $0), in: pixels) }
        }
    }

    /// The brightness at the offsets from a point along a direction, or −1 at a point less than `border` pixels from the end of the image.
    func profile(at base: CGPoint, along direction: CGVector, offsets: [Double], border: Double) -> [Float] {
        let right = Double(width) - border
        let bottom = Double(height) - border
        return pixels.withUnsafeBufferPointer { pixels in
            offsets.map { offset -> Float in
                let p = CGPoint(x: base.x + direction.dx * offset, y: base.y + direction.dy * offset)
                guard p.x > border, p.y > border, p.x < right, p.y < bottom else { return -1 }
                return value(p, in: pixels)
            }
        }
    }

    /// The brightness at a point, or nil for a point outside the image.
    func valueInside(_ point: CGPoint) -> Float? {
        guard point.x >= 0, point.y >= 0, point.x < Double(width), point.y < Double(height) else { return nil }
        return value(point)
    }
}

/// A straight edge in preview pixels.
struct EdgeLine {
    var point: CGPoint
    /// A unit vector along the line.
    var direction: CGVector
    /// The number of samples that agree with the line.
    var support: Int

    /// The unit normal of the line. In the fit, it points out of the photo.
    var outward: CGVector { CGVector(dx: direction.dy, dy: -direction.dx) }
    var inward: CGVector { CGVector(dx: -direction.dy, dy: direction.dx) }

    /// The signed distance of a point from the line. The sign follows `outward`.
    func offset(of p: CGPoint) -> Double {
        (p.x - point.x) * direction.dy - (p.y - point.y) * direction.dx
    }
}

/// Finds the exact edges of one photo near a rough box.
///
/// The fit looks at the brightness across each side of the box. It finds the paper edge first.
/// Then it looks inward for the edge between a white frame and the picture.
/// A logo or a mark in the frame disturbs only a few samples, and the robust fit ignores them.
enum EdgeFit {
    /// The edges of one photo, as two rectangles with the same angle.
    struct Result {
        /// The outer edge of the photo paper.
        var paper: CropBox
        /// The edge of the picture inside a white frame. Without a frame, this is the paper edge.
        var picture: CropBox
        var hasFrame: Bool

        /// The edges for a box. They take the angle of the picture.
        var edges: DetectedEdges {
            DetectedEdges(angle: picture.angle, paperCenter: paper.center, paperSize: paper.size,
                          pictureCenter: picture.center, pictureSize: picture.size)
        }
    }

    /// How far out from the rough side the fit looks for the paper edge, in millimetres.
    /// The rough box sometimes follows the picture inside a white frame, so the search reaches past a frame.
    static let paperSearchOutMM = 8.0
    /// How far in from the rough side the fit looks for the paper edge, in millimetres.
    static let paperSearchInMM = 3.0
    /// How far inside the rough side the fit looks again when it finds no paper edge, in millimetres.
    static let paperRetryInMM = 6.0
    /// The part of the samples that must lie on the line in the deeper search. A deckled edge gives a step on fewer samples.
    static let deepPaperSupport = 0.25
    /// The widest white frame that the fit looks for, in millimetres.
    static let frameSearchMM = 14.0

    /// `others` are the rough boxes of the other photos on the bed. A paper edge inside one of them is the edge of that photo.
    static func refine(_ rough: CropBox, in image: GreyImage, others: [CropBox] = []) -> Result? {
        guard let first = fit(rough, others: others, in: image) else { return nil }
        // Vision can find only a part of a photo, for example a dark part of the picture.
        // Then the white frame continues past one side of the box. Grow the box to the end of the frame and fit again.
        // The end of the frame is near the paper edge of a grown side. The fit looks for that edge only close to it.
        guard let (grown, moved) = grown(rough: first.result.paper, fit: first, in: image),
              let second = fit(grown, keeping: moved, others: others, in: image) else { return first.result }
        return second.result
    }

    /// One fit of the four sides. `framedSides` tells which sides show the edge between a white frame and the picture.
    private struct Fit {
        var result: Result
        var framedSides: [Bool]
    }

    /// The sides in `kept` lie near the end of a white frame. The fit looks for their paper edge only close to the rough side.
    private static func fit(_ rough: CropBox, keeping kept: [Bool] = [false, false, false, false], others: [CropBox],
                            in image: GreyImage) -> Fit? {
        let scale = image.scale
        let corners = rough.corners.map { CGPoint(x: $0.x * scale, y: $0.y * scale) }
        // The sides in the order of `Side`. The corners go clockwise on the screen.
        let sides = Side.allCases.map { (corners[side: $0], corners[side: $0.next]) }

        var paperLines: [EdgeLine?] = []
        var bareLid = false
        var faint = [false, false, false, false]
        for (index, (start, end)) in sides.enumerated() {
            if kept[index] {
                // A frame as bright as the lid seems to continue over the lid up to the next photo or the end of the scan.
                // A faint edge stops it. It can lie far inside the grown side.
                if let line = fitFaintSide(from: start, to: end, reach: faintKeptMM, depth: faintKeptDepthMM, in: image) {
                    paperLines.append(line)
                    faint[index] = true
                } else {
                    paperLines.append(fitFrameEnd(from: start, to: end, in: image))
                }
            } else {
                var side = fitPaperSide(from: start, to: end, others: others, in: image)
                // Vision can put a side far out on a dark page, for example up to the next photo. Then look deeper inside.
                if side.line == nil {
                    side = fitPaperSide(from: start, to: end, depth: paperRetryInMM, others: others, in: image)
                }
                paperLines.append(side.line)
                bareLid = bareLid || side.bareLid
                faint[index] = side.faint
            }
        }
        // Vision can find only a part of a light photo. When the other sides show a faint edge, look for this side farther out.
        if faint.filter({ $0 }).count >= 2 {
            for (index, side) in sides.enumerated() where !kept[index] && !faint[index] {
                guard let line = fitFaintSide(from: side.0, to: side.1, reach: faintRetryMM, in: image) else { continue }
                paperLines[index] = line
                faint[index] = true
            }
        }
        // A frameless photo on the lid has the bare lid right outside the step down into it.
        // The lid lies outside three sides or more, or between this photo and another photo.
        // Then that step is the edge of the photo. A dark album page has the lid on one side at most, so its marks do not become photos.
        // A white frame is darker than the lid, so the step from the frame into the picture does not count.
        // The outer edge of a white frame on the lid counts: it is the paper edge.
        // Vision can put a side out on the lid. Then the side shows no step up to a paper.
        // A step up in the picture near the edge is not the paper edge either. The paper cannot lie inside the photo edge.
        // A step past the lid is the edge of another photo. The paper cannot lie past the bare lid either.
        // A faint edge of a light paper already lies at the end of the lid. The step down into a dark picture inside it does not count.
        let darkLines = sides.enumerated().map { index, side -> EdgeLine? in
            guard !kept[index], !faint[index], let dark = fitDarkSide(from: side.0, to: side.1, in: image),
                  isLidOutside(dark, from: side.0, to: side.1, in: image) else { return nil }
            return dark
        }
        // A faint side also has the bare lid right outside it.
        if bareLid || darkLines.compactMap({ $0 }).count + faint.filter({ $0 }).count >= 3 {
            for index in sides.indices where darkLines[index] != nil {
                paperLines[index] = darkLines[index]
            }
        }
        var pictureSides = sides.enumerated().map { index, side in
            fitPictureSide(inside: paperLines[index] ?? roughLine(from: side.0, to: side.1), from: side.0, to: side.1, in: image)
        }
        // Snow or sky can touch the frame along a part of a side. When two other sides show the picture edge,
        // a side with a white frame needs fewer samples on its line.
        if pictureSides.filter({ $0.line != nil }).count >= 2 {
            for (index, side) in sides.enumerated() where pictureSides[index].line == nil && pictureSides[index].white {
                pictureSides[index] = fitPictureSide(inside: paperLines[index] ?? roughLine(from: side.0, to: side.1), from: side.0, to: side.1,
                                                     support: lowPictureSupport, in: image)
            }
        }
        let pictureLines = pictureSides.map(\.line)

        let roughLines = sides.map { roughLine(from: $0.0, to: $0.1) }
        let paper = paperLines.enumerated().map { $0.element ?? roughLines[$0.offset] }
        guard let paperAngle = angle(of: paperLines, near: rough.angle) else { return nil }

        // Use the picture edges for the angle when they agree with each other.
        // A trimmed photo can keep its white frame on one side or on two opposite sides only. The other sides show no white frame.
        // A light picture can hide the picture edge on one of the two framed sides.
        let white = pictureSides.map(\.white)
        let trimmed = white == [true, false, true, false] || white == [false, true, false, true] || white.filter { $0 }.count == 1
        // Picture edges on two opposite sides also show a frame. A thin frame on a third side can give too few points for a line.
        let opposite = (pictureLines[side: .top] != nil && pictureLines[side: .bottom] != nil)
            || (pictureLines[side: .right] != nil && pictureLines[side: .left] != nil)
        let framed = opposite || pictureLines.compactMap { $0 }.count >= (trimmed ? 1 : 3)
        let pictureAngle = framed ? (angle(of: pictureLines, near: paperAngle) ?? paperAngle) : paperAngle
        let paperBox = rectangle(paper, angle: pictureAngle, scale: scale)
        var pictureBox = paperBox
        if framed {
            // A light part of the picture can touch the frame on one side. Then that side shows no picture edge.
            // The frame of a photo is about as wide on opposite sides, so the side takes the frame width of the opposite side.
            let widths = zip(paper, pictureLines).map { paperLine, line in line.map { abs(paperLine.offset(of: $0.point)) } }
            // A side without a white frame has the picture up to the paper edge.
            let lines = zip(Side.allCases, pictureLines).map { side, line -> EdgeLine in
                if let line { return line }
                guard white[side: side], let width = widths[side: side.opposite] else { return paper[side: side] }
                var edge = paper[side: side]
                edge.point = edge.point.moved(edge.inward, by: width)
                return edge
            }
            pictureBox = rectangle(lines, angle: pictureAngle, scale: scale)
        }
        return Fit(result: Result(paper: paperBox, picture: pictureBox, hasFrame: framed),
                   framedSides: pictureLines.map { $0 != nil })
    }

    // MARK: Growth

    /// The narrowest white frame that the growth follows, in millimetres.
    static let growFrameMM = 1.5
    /// How far the frame must continue past a side before the box grows, in millimetres.
    static let growMinimumMM = 3.0

    /// The rough box with a side moved out to the end of the white frame, and the sides that moved. Nil if no side moves.
    /// A side moves only if it shows no frame edge itself, and the frames of both sides next to it continue past it.
    /// A side of a whole photo has the darker page right outside it, so the frames next to it stop there.
    private static func grown(rough paper: CropBox, fit: Fit, in image: GreyImage) -> (CropBox, [Bool])? {
        guard fit.result.hasFrame else { return nil }
        let scale = image.scale
        let pixelsPerMM = image.pixelsPerMM
        let picture = fit.result.picture
        // Work in preview pixels, in the frame of the paper box, with the origin at its centre.
        let paperFrame = CropBox(center: CGPoint(x: paper.center.x * scale, y: paper.center.y * scale), size: .zero, angle: paper.angle)
        func point(_ a: Double, _ b: Double) -> CGPoint { paperFrame.toBed(CGPoint(x: a, y: b)) }
        let pictureLocal = paperFrame.toLocal(CGPoint(x: picture.center.x * scale, y: picture.center.y * scale))
        let pictureU = pictureLocal.x
        let pictureV = pictureLocal.y
        let halfWidth = paper.size.width * scale / 2
        let halfHeight = paper.size.height * scale / 2
        // The paper edge and the picture edge of each side, as positions across that side, in the order of `Side`.
        let paperEdges = [-halfHeight, halfWidth, halfHeight, -halfWidth]
        let pictureEdges = [pictureV - picture.size.height * scale / 2, pictureU + picture.size.width * scale / 2,
                            pictureV + picture.size.height * scale / 2, pictureU - picture.size.width * scale / 2]

        /// How far the frame of one side continues past the paper edge of a side next to it, in pixels.
        func run(ofFrame frame: Side, past side: Side) -> Double? {
            guard fit.framedSides[side: frame] else { return nil }
            let width = abs(pictureEdges[side: frame] - paperEdges[side: frame])
            guard width >= growFrameMM * pixelsPerMM else { return nil }
            let middle = (pictureEdges[side: frame] + paperEdges[side: frame]) / 2
            // Sample across the middle half of the frame. The brightest value tolerates a small error in the angle.
            let across = [middle - width / 4, middle, middle + width / 4]
            let alongWidth = frame.isHorizontal
            func value(_ along: Double) -> Float? {
                let values = across.map { across -> Float? in
                    image.valueInside(alongWidth ? point(along, across) : point(across, along))
                }
                return values.contains { $0 == nil } ? nil : values.compactMap { $0 }.max()
            }
            // The brightness of the frame is its median inside the box.
            let length = alongWidth ? halfWidth : halfHeight
            var inside = stride(from: -0.8 * length, through: 0.8 * length, by: 1).compactMap(value)
            guard !inside.isEmpty else { return nil }
            let white = AutoCrop.median(&inside)
            guard white > 0.55 else { return nil }
            let start = paperEdges[side: side]
            let outward: Double = start < 0 ? -1 : 1
            // The frame ends where the brightness leaves the level of the frame: at a darker page or at a brighter lid.
            var distance = 0.0
            while let brightness = value(start + outward * (distance + 0.5)), abs(brightness - white) < 0.15 {
                distance += 0.5
            }
            // The end of the frame lies between the last sample in the frame and the first sample outside it.
            return distance + 0.25
        }

        /// True if the bare lid lies right outside the paper edge of a side. A frame as bright as the lid can seem to continue
        /// over the lid to the frame of the next photo. The box must not grow over the lid.
        func isLidOutside(_ side: Side) -> Bool {
            let outward: Double = paperEdges[side: side] < 0 ? -1 : 1
            let length = side.isHorizontal ? halfWidth : halfHeight
            var values = stride(from: -0.6 * length, through: 0.6 * length, by: 2).flatMap { along in
                [0.5, 1.0, 1.5, 2.0].compactMap { mm -> Float? in
                    let across = paperEdges[side: side] + outward * mm * pixelsPerMM
                    return image.valueInside(side.isHorizontal ? point(along, across) : point(across, along))
                }
            }
            return !values.isEmpty && AutoCrop.median(&values) > image.lidLevel - 0.015
        }

        var edges = paperEdges
        for side in Side.allCases where !fit.framedSides[side: side] && !isLidOutside(side) {
            let runs = [side.next, side.previous].compactMap { run(ofFrame: $0, past: side) }
            guard runs.count == 2, let shorter = runs.min(), let longer = runs.max() else { continue }
            // Both frames must end at about the same place: the far side of the photo.
            guard shorter >= growMinimumMM * pixelsPerMM, longer - shorter < growMinimumMM * pixelsPerMM else { continue }
            edges[side: side] += (edges[side: side] < 0 ? -1 : 1) * shorter
        }
        guard edges != paperEdges else { return nil }
        var box = paper
        let centerU = (edges[side: .right] + edges[side: .left]) / 2
        let centerV = (edges[side: .top] + edges[side: .bottom]) / 2
        let center = point(centerU, centerV)
        box.center = CGPoint(x: center.x / scale, y: center.y / scale)
        box.size = CGSize(width: (edges[side: .right] - edges[side: .left]) / scale,
                          height: (edges[side: .bottom] - edges[side: .top]) / scale)
        return (box, zip(edges, paperEdges).map { $0 != $1 })
    }

    // MARK: Sides

    private static func roughLine(from start: CGPoint, to end: CGPoint) -> EdgeLine {
        let length = start.distance(to: end)
        return EdgeLine(point: start, direction: CGVector(dx: (end.x - start.x) / length, dy: (end.y - start.y) / length), support: 0)
    }

    /// The points along a side where the fit samples, without the ends near the corners.
    private static func samples(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        let length = start.distance(to: end)
        let count = Int(length * 0.8)
        guard count > 10 else { return [] }
        return (0..<count).map { index in
            let t = 0.1 + 0.8 * Double(index) / Double(count - 1)
            return CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
        }
    }

    /// The paper edge is the outermost step from a darker page up to the brighter paper.
    /// A step down, for example from a neighbouring photo to the page, does not count.
    /// `bareLid` is true when the side has the bare lid outside it, with another photo past the lid.
    private static func fitPaperSide(from start: CGPoint, to end: CGPoint, depth: Double = paperSearchInMM, others: [CropBox],
                                     in image: GreyImage) -> (line: EdgeLine?, bareLid: Bool, faint: Bool) {
        let line = roughLine(from: start, to: end)
        let normal = line.outward
        let step = 0.5
        let pixelsPerMM = image.pixelsPerMM
        let offsets = stride(from: paperSearchOutMM * pixelsPerMM, through: -depth * pixelsPerMM, by: -step).map { $0 }
        // The profile index of the point 1 mm outside the rough side. Vision can put the side a little off the edge.
        let roughIndex = offsets.lastIndex(where: { $0 >= pixelsPerMM }) ?? 0
        func profile(at base: CGPoint) -> (profile: [Float], gradient: [Float]) {
            let profile = image.profile(at: base, along: normal, offsets: offsets)
            // The profile runs inward, so a step up to the paper is positive.
            return (profile, slope(of: profile))
        }
        // A light strip past the ends of the side is the bare bed or the edge of the scan, not the paper of this photo.
        let reach = lidCheckMM * pixelsPerMM
        let beyond = [CGPoint(x: start.x - line.direction.dx * reach, y: start.y - line.direction.dy * reach),
                      CGPoint(x: end.x + line.direction.dx * reach, y: end.y + line.direction.dy * reach)]
        let lidAllowed = !beyond.contains { base in
            let (values, gradient) = profile(at: base)
            return lidStep(values, gradient, before: roughIndex) != nil
        }
        // A light paper can be only a little darker than the lid. Then its edge is the end of a strip of bare lid.
        if let paper = fitFaintSide(from: start, to: end, reach: faintSearchOutMM, in: image) {
            return (paper, false, true)
        }
        var points: [CGPoint] = []
        for base in samples(from: start, to: end) {
            let (profile, gradient) = profile(at: base)
            // A light paper can lie against the lid or the end of the scan, which is brighter still.
            // Then the paper edge is a step down from the lid to the paper.
            if lidAllowed, let lid = lidStep(profile, gradient, before: roughIndex) {
                let offset = offsets[lid + 1] + step * subPixel(gradient.map { -$0 }, lid)
                points.append(base.moved(normal, by: offset))
                continue
            }
            // A deeper search keeps only the steps inside the rough side. Outside it lie the edges of the photo beside this one.
            let first = depth > paperSearchInMM ? offsets.firstIndex(where: { $0 < 0 }) ?? 0 : 0
            guard let strongest = gradient[first...].max(), strongest > 0.08 else { continue }
            let steps = gradient.indices.filter { index in
                index >= first && gradient[index] >= max(0.08, strongest * 0.5) && isPeak(gradient, index) && !isDarkLine(profile, at: index)
            }
            // A step that falls back to the page before the rough side is the edge of a photo beside this one.
            guard let index = steps.first(where: { !fallsBack(profile, after: $0, before: roughIndex) }) ?? steps.first
            else { continue }
            let offset = offsets[index + 1] - step * subPixel(gradient, index)
            points.append(base.moved(normal, by: offset))
        }
        let support = depth > paperSearchInMM ? deepPaperSupport : 0.4
        guard let paper = robustLine(points, minimumSupport: support, along: line.direction) else { return (nil, false, false) }
        guard isOpenStrip(from: start, to: end, outTo: paper, reach: reach, others: others, in: image) else { return (paper, false, false) }
        // A white frame with a light picture edge can look like the lid. The shadow of the frame edge tells them apart.
        guard let dark = fitDarkSide(from: start, to: end, in: image),
              isLidOutside(dark, from: start, to: end, in: image) else { return (paper, false, false) }
        return (dark, true, false)
    }

    /// How much darker than the lid level the bare lid next to a photo can be. The photo can cast a light shadow.
    /// A white frame is darker still.
    static let lidShadow: Float = 0.04
    /// How far outside a photo edge the fit looks for the shadow of the outer edge of a white frame, in millimetres.
    static let frameShadowSearchMM = 7.0

    /// True if the strip 1 mm to 2 mm outside a line is about as bright as the bare lid.
    /// The outer edge of a white frame casts a thin dark line on the lid. If that line lies outside, the strip is a frame, not the lid.
    private static func isLidOutside(_ line: EdgeLine, from start: CGPoint, to end: CGPoint, in image: GreyImage) -> Bool {
        let pixelsPerMM = image.pixelsPerMM
        let outward = line.outward
        let offsets = Array(stride(from: pixelsPerMM, through: frameShadowSearchMM * pixelsPerMM, by: 0.5))
        let profiles = samples(from: start, to: end).map { base -> [Float] in
            // Move the sample onto the line first.
            let onLine = line.offset(of: base)
            return image.profile(at: base, along: outward, offsets: offsets.map { $0 - onLine })
        }
        let near = Int(pixelsPerMM / 0.5)
        var values = profiles.flatMap { $0.prefix(near + 1) }
        guard !values.isEmpty else { return false }
        let strip = AutoCrop.median(&values)
        guard strip > image.lidLevel - lidShadow else { return false }
        // A dip that rises back to the strip is the shadow of a paper edge. A photo past the lid gives a drop that stays down.
        let shadows = profiles.filter { profile in
            guard let dip = profile.indices.first(where: { profile[$0] < strip - 0.08 }) else { return false }
            return profile[dip...].contains { $0 > strip - 0.03 }
        }
        return shadows.count * 4 < profiles.count
    }

    /// The edge of a photo without a white frame on the light lid: the clearest step down from the lid into the photo near the rough side.
    private static func fitDarkSide(from start: CGPoint, to end: CGPoint, in image: GreyImage) -> EdgeLine? {
        let line = roughLine(from: start, to: end)
        let normal = line.outward
        let step = 0.5
        let pixelsPerMM = image.pixelsPerMM
        let offsets = stride(from: paperSearchInMM * pixelsPerMM, through: -paperSearchInMM * pixelsPerMM, by: -step).map { $0 }
        var points: [CGPoint] = []
        for base in samples(from: start, to: end) {
            let profile = image.profile(at: base, along: normal, offsets: offsets)
            // The profile runs inward, so a step down into the photo is negative.
            let gradient = slope(of: profile)
            guard let index = gradient.indices.min(by: { gradient[$0] < gradient[$1] }), gradient[index] < -0.08 else { continue }
            let offset = offsets[index + 1] - step * subPixel(gradient.map { -$0 }, index)
            points.append(base.moved(normal, by: offset))
        }
        return robustLine(points, minimumSupport: 0.4, along: line.direction)
    }

    /// True when the paper edge outside the rough side is the edge of another photo, with a strip of bare lid between the two.
    /// Then this photo has no white frame, and its edge is the step down from the lid near the rough side.
    /// The paper edge must lie at the rough box of another photo, or the strip must be as bright as the lid.
    /// The light strip must also continue past both ends of the side.
    /// The white frame of a photo ends at its corners. Past the corners lies the page.
    private static func isOpenStrip(from start: CGPoint, to end: CGPoint, outTo paper: EdgeLine, reach: Double, others: [CropBox],
                                    in image: GreyImage) -> Bool {
        let line = roughLine(from: start, to: end)
        let normal = line.outward
        let pixelsPerMM = image.pixelsPerMM
        // The paper line runs the same way as the side, so a point inside it has a negative offset.
        let width = -paper.offset(of: CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2))
        guard width > pixelsPerMM else { return false }
        let scale = image.scale
        let middle = CGPoint(x: (start.x + end.x) / 2 + normal.dx * width, y: (start.y + end.y) / 2 + normal.dy * width)
        let bedMiddle = CGPoint(x: middle.x / scale, y: middle.y / scale)
        let atOther = others.contains { $0.distanceOutside(bedMiddle) < 1.5 * Bed.unitsPerMM }
        func value(_ base: CGPoint) -> Float {
            let p = base.moved(normal, by: width / 2)
            // The area past the end of the scan is as bright as the lid.
            return image.valueInside(p) ?? 1
        }
        var inside = samples(from: start, to: end).map(value)
        guard !inside.isEmpty else { return false }
        let strip = AutoCrop.median(&inside)
        // Vision can miss the other photo. Then a strip as bright as the lid shows the bare lid too. A white frame is darker.
        guard atOther ? strip > lightPaper : strip > lidBrightness - 0.01 else { return false }
        // Past each end, the strip must stay light for about its own width: the lid between the photos is about as wide
        // across the side as along it. A photo past the crossing of two strips is darker, so the test stops short of it.
        let run = min(reach, max(width, pixelsPerMM))
        let ends = [(start, -1.0), (end, 1.0)]
        return ends.allSatisfy { point, sign in
            stride(from: pixelsPerMM, through: run, by: 0.5).allSatisfy { distance in
                value(CGPoint(x: point.x + line.direction.dx * sign * distance, y: point.y + line.direction.dy * sign * distance)) > strip - 0.08
            }
        }
    }

    /// The end of a white frame is the innermost clear step near the rough side.
    /// Outside the frame lies a darker page or a brighter lid, so the step can go up or down.
    /// A narrow strip of page can lie between the frame and the lid. Then the step to the lid is outside the frame end.
    private static func fitFrameEnd(from start: CGPoint, to end: CGPoint, in image: GreyImage) -> EdgeLine? {
        let line = roughLine(from: start, to: end)
        let normal = line.outward
        let step = 0.5
        let pixelsPerMM = image.pixelsPerMM
        let offsets = stride(from: pixelsPerMM, through: -pixelsPerMM, by: -step).map { $0 }
        var points: [CGPoint] = []
        for base in samples(from: start, to: end) {
            let profile = image.profile(at: base, along: normal, offsets: offsets)
            let gradient = slope(of: profile).map(abs)
            guard let strongest = gradient.max(), strongest > 0.08 else { continue }
            // The profile runs inward, so the last clear step is the innermost.
            guard let index = gradient.indices.last(where: { index in
                gradient[index] >= max(0.08, strongest * 0.5) && isPeak(gradient, index)
            }) else { continue }
            let offset = offsets[index + 1] - step * subPixel(gradient, index)
            points.append(base.moved(normal, by: offset))
        }
        return robustLine(points, minimumSupport: 0.4, along: line.direction)
    }

    /// The picture edge is the first clear drop in brightness inward from a white frame.
    /// The result also tells if the side shows a white frame. A side without a white frame has no picture edge.
    private static func fitPictureSide(inside paper: EdgeLine, from start: CGPoint, to end: CGPoint,
                                       support: Double = 0.35, in image: GreyImage) -> (line: EdgeLine?, white: Bool) {
        let inward = paper.inward
        let step = 0.5
        let depth = frameSearchMM * image.pixelsPerMM
        let offsets = stride(from: 1.5, through: depth, by: step).map { $0 }
        var points: [CGPoint] = []
        var framed = 0
        let bases = samples(from: start, to: end).map { point -> CGPoint in
            // Move each sample onto the fitted paper edge.
            let distance = paper.offset(of: point)
            return point.moved(paper.inward, by: distance)
        }
        for base in bases {
            let profile = image.profile(at: base, along: inward, offsets: offsets)
            // A white frame starts right at the paper edge.
            guard profile.prefix(3).allSatisfy({ $0 > 0.55 }) else { continue }
            framed += 1
            let white = profile.prefix(3).reduce(0, +) / 3
            let gradient = slope(of: profile).map { -$0 }
            // A soft edge of a light picture drops over some pixels. The drop over 2 pixels finds it.
            let wide = profile.indices.map { $0 >= 2 && $0 + 2 < profile.count ? profile[$0 - 2] - profile[$0 + 2] : 0 }
            guard let first = gradient.indices.first(where: { index in
                (gradient[index] > 0.06 && isPeak(gradient, index) && profile[index + 1] < white - 0.04)
                    || (index + 3 < profile.count && wide[index + 1] > 0.035 && isPeak(wide, index + 1) && profile[index + 3] < white - 0.04)
            }) else { continue }
            // A soft edge has small peaks on its shoulder. The edge is at the steepest point of the whole drop.
            var index = first
            var next = first + 1
            while next < gradient.count, gradient[next] > 0.03 {
                if gradient[next] > gradient[index] { index = next }
                next += 1
            }
            // The frame must stay white up to the start of the drop. A soft edge is already darker at its steepest point.
            var start = first
            while start > 0, gradient[start - 1] > 0.03 { start -= 1 }
            guard profile[0...start].allSatisfy({ $0 > white - 0.12 }) else { continue }
            let offset = offsets[index + 1] + step * subPixel(gradient, index)
            points.append(base.moved(inward, by: offset))
        }
        let all = bases.count
        let fitted = robustLine(points, minimumSupport: support, of: all, along: paper.direction)
        guard all > 0, Double(framed) > Double(all) * 0.5 else { return (nil, false) }
        guard let line = fitted else { return (nil, true) }
        // The picture edge runs nearly parallel to the paper edge.
        let cross = line.direction.dx * paper.direction.dy - line.direction.dy * paper.direction.dx
        guard abs(asin(cross)) < 2 * .pi / 180 else { return (nil, true) }
        return (line, true)
    }

    /// The part of the samples that must lie on a picture edge when two other sides show their picture edges.
    static let lowPictureSupport = 0.2

    /// The brightness of the lid and of the area past the end of the scan.
    static let lidBrightness: Float = 0.95
    /// How far past the ends of a side the fit looks for a light strip along the side, in millimetres.
    static let lidCheckMM = 8.0
    /// A light paper is at least this bright. A dark page is darker.
    static let lightPaper: Float = 0.6

    /// The index of a step down from the lid to a light paper, outside the rough side. Nil if the profile has no such step.
    /// After the step, the profile must stay at the paper for 1 mm. A step down to a dark page is the edge of the page.
    private static func lidStep(_ profile: [Float], _ gradient: [Float], before end: Int) -> Int? {
        guard let first = profile.firstIndex(where: { $0 < lidBrightness }), first > 1, first < end,
              profile[0..<first].allSatisfy({ $0 >= lidBrightness }) else { return nil }
        let paper = profile[min(first + 1, profile.count - 1)..<min(first + 6, end)]
        guard !paper.isEmpty, paper.allSatisfy({ $0 > lightPaper && $0 < lidBrightness - 0.05 }) else { return nil }
        // The steepest point of the step, near the first sample below the lid.
        let range = max(first - 2, 0)...min(first, gradient.count - 1)
        return range.min { gradient[$0] < gradient[$1] }
    }

    /// The faint edge of a light paper near a side: the end of a strip of bare lid. Nil if most samples show no such edge.
    /// Vision can find the picture inside a white frame. So the fit looks past a frame outward, by `reach` millimetres,
    /// and inward by `depth` millimetres.
    private static func fitFaintSide(from start: CGPoint, to end: CGPoint, reach: Double, depth: Double = faintSearchInMM,
                                     in image: GreyImage) -> EdgeLine? {
        let line = roughLine(from: start, to: end)
        let normal = line.outward
        let step = 0.5
        let pixelsPerMM = image.pixelsPerMM
        let offsets = stride(from: reach * pixelsPerMM, through: -depth * pixelsPerMM, by: -step).map { $0 }
        let border = scanEndMM * pixelsPerMM
        let bases = samples(from: start, to: end)
        let points = bases.compactMap { base -> CGPoint? in
            // The end of the scan can show a bright strip. A sample near the end of the image does not count as lid.
            let values = image.profile(at: base, along: normal, offsets: offsets, border: border)
            guard let index = faintLidEdge(values, lid: image.lidLevel, pixelsPerMM: pixelsPerMM, step: step) else { return nil }
            let offset = offsets[0] - step * index
            return base.moved(normal, by: offset)
        }
        // A paper with a deckled edge gives points that scatter about the line. Most samples must then find the edge.
        return robustLine(points, minimumSupport: 0.5, of: bases.count, along: line.direction)
            ?? robustLine(points, minimumSupport: 0.7, of: bases.count, along: line.direction, tolerance: deckleTolerance * pixelsPerMM)
    }

    /// How much darker than the lid level the bare lid can be. The lid between two photos lies a little in their shadow.
    static let faintLidTolerance: Float = 0.04
    /// The smallest step from the lid down to a light paper.
    static let faintStep: Float = 0.012
    /// The darkest light paper that the faint edge fit accepts, below the lid level.
    static let faintPaperDepth: Float = 0.15
    /// How far out from the rough side the faint edge fit looks, in millimetres.
    /// Vision can find only the picture, or only a part of it. Then the paper edge lies far outside the rough side.
    static let faintSearchOutMM = 15.0
    /// How far the points of a deckled edge can lie from its line, in millimetres.
    static let deckleTolerance = 0.5
    /// How far out from a grown side the faint edge fit looks, in millimetres. The growth stops at the end of a frame or past it.
    static let faintKeptMM = 3.0
    /// How far in from a grown side the faint edge fit looks, in millimetres.
    static let faintKeptDepthMM = 30.0
    /// How far out from the rough side the faint edge fit looks again, when the other sides of the photo show a faint edge.
    static let faintRetryMM = 20.0
    /// How far in from the rough side the faint edge fit looks, in millimetres.
    static let faintSearchInMM = 8.0
    /// The width of the strip at the end of the image where the faint edge fit sees no lid, in millimetres.
    static let scanEndMM = 2.5

    /// The edge of a light paper that is only a little darker than the lid, as a part index of the inward profile.
    /// Nil if the profile shows no such edge.
    /// The edge is the outermost step down from a strip of bare lid to a paper that stays at one level from 1 mm to 1.75 mm inside.
    /// The paper is darker than the lid level. The profile gives −1 near the end of the image, where a bright strip can lie.
    /// A thin shadow line can lie on the edge. The edge is where the profile leaves the paper level, seen from inside.
    private static func faintLidEdge(_ profile: [Float], lid: Float, pixelsPerMM: Double, step: Double) -> Double? {
        let perMM = pixelsPerMM / step
        let window = max(3, Int(0.75 * perMM))
        let near = Int(1.0 * perMM)
        let far = Int(1.75 * perMM)
        // One buffer for all medians, so that each median makes no new array.
        var scratch: [Float] = []
        scratch.reserveCapacity(max(window, far - near))
        func median(_ range: Range<Int>) -> Float {
            scratch.removeAll(keepingCapacity: true)
            scratch.append(contentsOf: profile[range])
            return AutoCrop.median(&scratch)
        }
        for edge in window..<(profile.count - far - 1) {
            // A quick test first: the median of the strip is not brighter than its brightest sample.
            // When even the brightest sample fails the tests below, the median fails them too.
            var brightest: Float = -.infinity
            var darkest: Float = .infinity
            for value in profile[(edge - window)..<edge] {
                brightest = max(brightest, value)
                darkest = min(darkest, value)
            }
            guard darkest >= 0, brightest >= lid - faintLidTolerance, profile[edge] < brightest - faintStep else { continue }
            let outside = median((edge - window)..<edge)
            // The step starts at the first sample that is darker than the strip of lid.
            guard outside >= lid - faintLidTolerance, profile[edge] < outside - faintStep,
                  !profile[(edge - window)..<edge].contains(where: { $0 < 0 }) else { continue }
            if let line = shadowLineEdge(profile, at: edge, outside: outside, lid: lid, perMM: perMM) { return line }
            // A white frame with a shadow line outside it is not lid. Its step into the picture is not the paper edge.
            guard !profile[max(0, edge - 2 * window)..<edge].contains(where: { $0 >= 0 && $0 < outside - shadowLineDepth }) else { continue }
            let inside = median((edge + 1)..<(edge + 1 + window))
            guard outside - inside >= faintStep, inside > lid - faintPaperDepth else { continue }
            // The paper must stay at one level from 1 mm to 1.75 mm inside the step. A narrow white frame is that wide.
            // The shadow line on the edge lies nearer than 1 mm.
            let level = median((edge + near)..<(edge + far))
            let span = profile[(edge + near)..<(edge + far)]
            guard outside - level >= faintStep, level < lid - faintStep, span.filter({ abs($0 - level) < 0.03 }).count * 10 >= span.count * 8 else { continue }
            // The step is sharp. The lid near a dark picture can grow darker slowly over some millimetres.
            let sharp = Int((0.25 * perMM).rounded())
            guard profile[edge + sharp] <= level + (outside - level) * 0.35 else { continue }
            let limit = max(faintStep, (outside - level) / 2)
            // Walk out from the paper to the first sample that leaves the paper level.
            var index = edge + near
            while index > edge - window, abs(profile[index - 1] - level) <= limit { index -= 1 }
            let inner = Double(abs(profile[index] - level))
            let outer = Double(abs(profile[index - 1] - level))
            let part = (Double(limit) - inner) / max(outer - inner, 1e-4)
            return Double(index) - min(max(part, 0), 1)
        }
        return nil
    }

    /// How much darker than the lid a shadow line on a paper edge is.
    static let shadowLineDepth: Float = 0.12

    /// The edge at a thin dark shadow line, as a part index of the inward profile. Nil if no such line starts at the index.
    /// The edge of a paper can cast a thin shadow line. A white frame can be as bright as the lid, and then only the line shows the edge.
    /// The line is narrower than 0.6 mm. Inside it, a light paper stays at one level. The edge is on the inner side of the line.
    private static func shadowLineEdge(_ profile: [Float], at start: Int, outside: Float, lid: Float, perMM: Double) -> Double? {
        let width = max(2, Int(0.6 * perMM))
        let near = Int(0.5 * perMM)
        let far = Int(1.25 * perMM)
        guard start + width + far < profile.count else { return nil }
        let line = start..<(start + width)
        guard let darkest = line.min(by: { profile[$0] < profile[$1] }), profile[darkest] < outside - shadowLineDepth else { return nil }
        var values = Array(profile[(darkest + near)..<(darkest + far)])
        let level = AutoCrop.median(&values)
        // The paper is not brighter than the lid outside the line. Past a frame and its line, the lid is brighter.
        // A paper can have a coarse texture. So the level is less strict than for the paper without a line.
        guard level > lid - faintPaperDepth, level <= outside + faintStep,
              values.filter({ abs($0 - level) < 0.04 }).count * 10 >= values.count * 7 else { return nil }
        // The inner side of the line is where the profile rises halfway from the line to the paper.
        let half = (profile[darkest] + level) / 2
        var index = darkest
        while index < darkest + width, profile[index] < half { index += 1 }
        guard index < darkest + width, index > darkest else { return nil }
        let below = Double(profile[index - 1])
        let above = Double(profile[index])
        return Double(index - 1) + (Double(half) - below) / max(above - below, 1e-4)
    }

    /// True when the dark side of a step up is only a narrow dark line, for example a groove in the page or a shadow.
    /// Outside the line, the profile is bright again. The edge of a paper has the page outside it for more than 1 mm.
    private static func isDarkLine(_ profile: [Float], at index: Int) -> Bool {
        let low = profile[index]
        let high = profile[min(index + 2, profile.count - 1)]
        // The profile goes in steps of half a pixel. Look from 1 to 4 pixels outside the step.
        let outside = profile[max(index - 8, 0)..<max(index - 2, 0)]
        // The lid can lie just outside a narrow strip of page. The lid does not count as the bright side of a line.
        guard let brightest = outside.filter({ $0 < lidBrightness }).max(), !outside.contains(where: { $0 >= lidBrightness }) else { return false }
        return brightest > low + (high - low) * 0.6
    }

    /// True when the profile drops back to its level outside a step up, between the step and a later index.
    /// Then the step is not the edge of this photo: between it and this photo lies the page again.
    private static func fallsBack(_ profile: [Float], after index: Int, before end: Int) -> Bool {
        let outside = profile[index]
        let inside = profile[min(index + 2, profile.count - 1)]
        let start = index + 3
        guard start < end else { return false }
        let lowest = profile[start..<end].min() ?? inside
        return lowest < outside + (inside - outside) * 0.4
    }

    /// The change of a profile over two samples, at each sample but the first and the last.
    private static func slope(of profile: [Float]) -> [Float] {
        (1..<profile.count - 1).map { profile[$0 + 1] - profile[$0 - 1] }
    }

    private static func isPeak(_ values: [Float], _ index: Int) -> Bool {
        let left = index > 0 ? values[index - 1] : -.infinity
        let right = index < values.count - 1 ? values[index + 1] : -.infinity
        return values[index] >= left && values[index] >= right
    }

    /// The position of a peak between samples, from a parabola through three values.
    private static func subPixel(_ values: [Float], _ index: Int) -> Double {
        guard index > 0, index < values.count - 1 else { return 0 }
        let a = Double(values[index - 1])
        let b = Double(values[index])
        let c = Double(values[index + 1])
        let denominator = a - 2 * b + c
        guard abs(denominator) > 1e-9 else { return 0 }
        return max(-0.5, min(0.5, 0.5 * (a - c) / denominator))
    }

    // MARK: Fit

    /// Fits a line through the points and ignores the points that do not agree.
    /// It tries lines through pairs of points, keeps the line with the most points near it,
    /// and then fits a line through those points by least squares.
    /// The result runs the same way as `along`, so that its normal points out of the photo.
    private static func robustLine(_ points: [CGPoint], minimumSupport: Double, of total: Int? = nil,
                                   along reference: CGVector, tolerance: Double = 0.8) -> EdgeLine? {
        let total = total ?? points.count
        guard points.count >= 10 else { return nil }
        var bestLine: EdgeLine?
        var bestCount = 0
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        points.withUnsafeBufferPointer { points in
            for _ in 0..<300 {
                let a = points[random(points.count)]
                let b = points[random(points.count)]
                let length = a.distance(to: b)
                guard length > Double(points.count) * 0.3 else { continue }
                let line = EdgeLine(point: a, direction: CGVector(dx: (b.x - a.x) / length, dy: (b.y - a.y) / length), support: 0)
                // Count the points first. Only a better line keeps its points.
                // Stop when the rest of the points cannot make this line better than the best line.
                var count = 0
                var left = points.count
                for point in points {
                    left -= 1
                    if abs(line.offset(of: point)) < tolerance {
                        count += 1
                    } else if count + left <= bestCount {
                        break
                    }
                }
                if count > bestCount {
                    bestCount = count
                    bestLine = line
                }
            }
        }
        let best = bestLine.map { line in points.filter { abs(line.offset(of: $0)) < tolerance } } ?? []
        guard Double(best.count) >= Double(total) * minimumSupport, var line = leastSquares(best) else { return nil }
        let near = points.filter { abs(line.offset(of: $0)) < tolerance }
        if let refit = leastSquares(near) { line = refit }
        line.support = near.count
        if line.direction.dx * reference.dx + line.direction.dy * reference.dy < 0 {
            line.direction = CGVector(dx: -line.direction.dx, dy: -line.direction.dy)
        }
        return line
    }

    private static func leastSquares(_ points: [CGPoint]) -> EdgeLine? {
        guard points.count >= 2 else { return nil }
        let n = Double(points.count)
        let mean = CGPoint(x: points.map(\.x).reduce(0, +) / n, y: points.map(\.y).reduce(0, +) / n)
        var xx = 0.0, xy = 0.0, yy = 0.0
        for p in points {
            let dx = p.x - mean.x
            let dy = p.y - mean.y
            xx += dx * dx
            xy += dx * dy
            yy += dy * dy
        }
        let theta = 0.5 * atan2(2 * xy, xx - yy)
        return EdgeLine(point: mean, direction: CGVector(dx: cos(theta), dy: sin(theta)), support: points.count)
    }

    // MARK: Rectangle

    /// The angle of the rectangle in degrees clockwise, from the fitted sides.
    /// Each side counts by the number of samples that agree with it.
    private static func angle(of lines: [EdgeLine?], near reference: Double) -> Double? {
        var sum = 0.0
        var weight = 0.0
        for (side, line) in zip(Side.allCases, lines) {
            guard let line else { continue }
            var degrees = atan2(line.direction.dy, line.direction.dx) * 180 / .pi
            // The left and right sides run at 90 degrees to the top and the bottom.
            if !side.isHorizontal { degrees -= 90 }
            // A line has no head, so bring the angle near the reference.
            while degrees - reference > 45 { degrees -= 90 }
            while degrees - reference < -45 { degrees += 90 }
            sum += degrees * Double(line.support)
            weight += Double(line.support)
        }
        return weight > 0 ? sum / weight : nil
    }

    /// The rectangle with the given angle whose sides pass through the middle of each line.
    private static func rectangle(_ lines: [EdgeLine], angle: Double, scale: Double) -> CropBox {
        // Work in the frame of the angle, with the origin at the origin of the image.
        let axes = CropBox(center: .zero, size: .zero, angle: angle)
        let top = axes.toLocal(lines[side: .top].point).y
        let right = axes.toLocal(lines[side: .right].point).x
        let bottom = axes.toLocal(lines[side: .bottom].point).y
        let left = axes.toLocal(lines[side: .left].point).x
        let middle = axes.toBed(CGPoint(x: (left + right) / 2, y: (top + bottom) / 2))
        let center = CGPoint(x: middle.x / scale, y: middle.y / scale)
        return CropBox(center: center, size: CGSize(width: abs(right - left) / scale, height: abs(bottom - top) / scale), angle: angle)
    }
}
