import CoreGraphics
import Foundation

/// Restores the colours and the contrast of a faded print.
/// Each photo gets its own correction from its own pixels.
/// A colour photo gets a stretch for each channel to the dark and bright points of that channel.
/// This removes the colour cast of faded dyes, because each dye fades by a different amount.
/// A black and white photo becomes pure grey, with its brightness stretched to its dark and bright points.
/// The measurement uses the middle part of the photo, because the edges can hold the white print border.
enum FadeRestore {
    /// The part of the pixels at each end that the stretch can clip.
    static let clip = 0.005
    /// The part of each edge that the measurement skips.
    static let inset = 0.1
    /// The largest change of a level, from 0 to 255, that does not need a correction.
    static let smallChange = 8
    /// A photo with less colour than this is black and white.
    /// The value is the spread of the colour that does not follow the brightness.
    /// A toned print, for example sepia, has a colour that follows the brightness, so it usually stays below the limit.
    static let monoLimit = 2.9
    /// A toned print with a stain or an uneven tone goes above `monoLimit`.
    /// The colour of such a print changes slowly over the paper, but it does not change at the edges in the picture.
    /// A photo whose colour changes less than this at its edges is black and white.
    /// The value is the change of colour divided by the change of brightness between near pixels.
    static let edgeColorLimit = 0.25
    /// Below this edge colour, a photo with a small colour spread is black and white too.
    static let edgeColorLimitLowSpread = 0.37
    static let lowSpread = 4.1

    /// A buffer of 8-bit sRGB pixels, 4 bytes for each pixel.
    struct Pixels {
        var width: Int
        var height: Int
        var bytes: [UInt8]

        init?(_ image: CGImage, width: Int, height: Int) {
            self.width = width
            self.height = height
            bytes = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
                else { return false }
                context.interpolationQuality = .medium
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            if !drawn { return nil }
        }

        func image() -> CGImage? {
            guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
            return CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        }

        /// Calls the closure with the offset of each pixel in the middle part.
        func forEachInterior(_ body: (Int) -> Void) {
            let x0 = Int(Double(width) * FadeRestore.inset), y0 = Int(Double(height) * FadeRestore.inset)
            for y in y0..<(height - y0) {
                for x in x0..<(width - x0) { body((y * width + x) * 4) }
            }
        }
    }

    /// The correction that a photo needs.
    enum Correction: Equatable {
        /// A table for each of the red, green and blue channels.
        case color([[UInt8]])
        /// A table for the brightness. The result is grey.
        case mono([UInt8])
    }

    /// The correction that the user can choose for each photo.
    /// The order of the cases is the order of the choices in a photo row.
    enum Kind: String, CaseIterable, Identifiable {
        case off
        case mono
        case color

        var id: String { rawValue }

        /// The icon of the choice in a photo row.
        var symbol: String {
            switch self {
            case .off: "nosign"
            case .color: "paintpalette"
            case .mono: "circle.lefthalf.filled"
            }
        }

        var label: String {
            switch self {
            case .off: "Ei korjausta"
            case .color: "Väri"
            case .mono: "Mustavalko"
            }
        }
    }

    /// Finds the correction that the photo needs. The photo can be small, for example a part of the preview.
    /// A photo that is already clear gets no correction.
    static func kind(of image: CGImage) -> Kind {
        guard let small = smallCopy(image) else { return .off }
        let kind: Kind = isMono(small) ? .mono : .color
        guard let correction = correction(kind, small) else { return .off }
        switch correction {
        case .color(let tables):
            if tables.map(change).max()! < smallChange { return .off }
        case .mono(let table):
            // A grey photo with a full range does not change.
            var chroma = 0, count = 0
            small.forEachInterior { i in
                let r = Int(small.bytes[i]), g = Int(small.bytes[i + 1]), b = Int(small.bytes[i + 2])
                chroma += max(r, g, b) - min(r, g, b)
                count += 1
            }
            if change(table) < smallChange, chroma < count * smallChange { return .off }
        }
        return kind
    }

    /// Gives the photo with the correction of the kind, or nil for no correction.
    /// The levels come from the photo itself.
    static func restore(_ image: CGImage, as kind: Kind) -> CGImage? {
        guard let small = smallCopy(image), let correction = correction(kind, small) else { return nil }
        return apply(correction, to: image)
    }

    /// Measures the correction of the kind on the photo, or nil for no correction.
    static func correction(_ kind: Kind, for image: CGImage) -> Correction? {
        guard let small = smallCopy(image) else { return nil }
        return correction(kind, small)
    }

    /// Applies the correction to one pixel at the offset.
    static func apply(_ correction: Correction, to p: UnsafeMutableBufferPointer<UInt8>, at i: Int) {
        switch correction {
        case .color(let tables):
            p[i] = tables[0][Int(p[i])]
            p[i + 1] = tables[1][Int(p[i + 1])]
            p[i + 2] = tables[2][Int(p[i + 2])]
        case .mono(let table):
            let value = table[(Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2])) / 3]
            p[i] = value
            p[i + 1] = value
            p[i + 2] = value
        }
    }

    /// A copy of the photo with at most 400 pixels on the long side. The measures need no more.
    static func smallCopy(_ image: CGImage) -> Pixels? {
        let scale = min(1, 400 / Double(max(image.width, image.height)))
        let width = max(Int(Double(image.width) * scale), 10), height = max(Int(Double(image.height) * scale), 10)
        return Pixels(image, width: width, height: height)
    }

    /// Measures the tables of the correction of the kind.
    static func correction(_ kind: Kind, _ small: Pixels) -> Correction? {
        switch kind {
        case .off:
            return nil
        case .mono:
            var histogram = [Int](repeating: 0, count: 256)
            small.forEachInterior { i in
                histogram[(Int(small.bytes[i]) + Int(small.bytes[i + 1]) + Int(small.bytes[i + 2])) / 3] += 1
            }
            return .mono(levels(histogram))
        case .color:
            var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 3)
            small.forEachInterior { i in
                for c in 0..<3 { histograms[c][Int(small.bytes[i + c])] += 1 }
            }
            return .color(histograms.map(levels))
        }
    }

    /// Applies the correction to all pixels of the photo.
    static func apply(_ correction: Correction, to image: CGImage) -> CGImage? {
        guard var pixels = Pixels(image, width: image.width, height: image.height) else { return nil }
        pixels.bytes.withUnsafeMutableBufferPointer { p in
            var i = 0
            switch correction {
            case .color(let tables):
                let (r, g, b) = (tables[0], tables[1], tables[2])
                while i < p.count {
                    p[i] = r[Int(p[i])]
                    p[i + 1] = g[Int(p[i + 1])]
                    p[i + 2] = b[Int(p[i + 2])]
                    i += 4
                }
            case .mono(let table):
                while i < p.count {
                    let value = table[(Int(p[i]) + Int(p[i + 1]) + Int(p[i + 2])) / 3]
                    p[i] = value
                    p[i + 1] = value
                    p[i + 2] = value
                    i += 4
                }
            }
        }
        return pixels.image()
    }

    /// True when the photo is black and white, also when the paper has a tone.
    /// A strongly faded colour print can look black and white too. When the measures do not agree, the photo gets the colour correction.
    /// That correction does little harm to a black and white photo, but the grey correction removes the colours of a colour photo.
    static func isMono(_ pixels: Pixels) -> Bool {
        let spread = colorSpread(pixels)
        if spread < monoLimit { return true }
        let edge = edgeColor(pixels)
        return edge < edgeColorLimit || (edge < edgeColorLimitLowSpread && spread < lowSpread)
    }

    /// The change of colour between near pixels, divided by the change of brightness between them.
    /// The measurement compares each pixel with the pixel two steps to the right.
    static func edgeColor(_ pixels: Pixels) -> Double {
        var color = 0.0, brightness = 0.0
        let x0 = Int(Double(pixels.width) * inset), y0 = Int(Double(pixels.height) * inset)
        func value(_ i: Int) -> (l: Double, red: Double, blue: Double) {
            let r = Double(pixels.bytes[i]), g = Double(pixels.bytes[i + 1]), b = Double(pixels.bytes[i + 2])
            let l = (r + g + b) / 3
            return (l, r - l, b - l)
        }
        for y in y0..<(pixels.height - y0) {
            for x in x0..<(pixels.width - x0 - 2) {
                let i = (y * pixels.width + x) * 4
                let a = value(i), b = value(i + 8)
                brightness += abs(a.l - b.l)
                color += hypot(a.red - b.red, a.blue - b.blue)
            }
        }
        return color / max(brightness, 1)
    }

    /// The spread of the colour that does not follow the brightness, in levels.
    /// The measurement sorts the pixels by brightness into 16 groups and finds the mean colour of each group.
    /// The result is the spread of the pixels around the mean colour of their group.
    static func colorSpread(_ pixels: Pixels) -> Double {
        var sums = [(rg: Double, bg: Double, n: Double)](repeating: (0, 0, 0), count: 16)
        var samples: [(group: Int, red: Double, blue: Double)] = []
        pixels.forEachInterior { i in
            let r = Double(pixels.bytes[i]), g = Double(pixels.bytes[i + 1]), b = Double(pixels.bytes[i + 2])
            let l = (r + g + b) / 3
            let group = min(Int(l) / 16, 15)
            sums[group].rg += r - l
            sums[group].bg += b - l
            sums[group].n += 1
            samples.append((group, r - l, b - l))
        }
        guard !samples.isEmpty else { return 0 }
        var total = 0.0
        for s in samples {
            let mean = sums[s.group]
            let dr = s.red - mean.rg / mean.n, db = s.blue - mean.bg / mean.n
            total += dr * dr + db * db
        }
        return (total / Double(samples.count)).squareRoot()
    }

    /// Makes a table that moves the dark point to 0 and the bright point to 255.
    static func levels(_ histogram: [Int]) -> [UInt8] {
        let low = Double(percentile(histogram, clip))
        let high = Double(percentile(histogram, 1 - clip))
        return (0..<256).map { v in
            let x = min(max((Double(v) - low) / max(high - low, 1), 0), 1)
            return UInt8((x * 255).rounded())
        }
    }

    static func percentile(_ histogram: [Int], _ part: Double) -> Int {
        let target = Double(histogram.reduce(0, +)) * part
        var sum = 0
        for (level, count) in histogram.enumerated() {
            sum += count
            if Double(sum) >= target { return level }
        }
        return 255
    }

    /// The largest change of a level that the table makes.
    static func change(_ table: [UInt8]) -> Int {
        table.enumerated().map { abs(Int($0.element) - $0.offset) }.max() ?? 0
    }
}
