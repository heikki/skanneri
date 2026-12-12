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
    /// A toned print, for example sepia, has a colour that follows the brightness, so it stays below the limit.
    /// A strongly faded colour print can also stay below the limit. It then gets the colour correction, which does little harm to a black and white photo.
    static let monoLimit = 2.9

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

    /// Gives the restored photo, or nil when the photo does not need a correction.
    static func restore(_ image: CGImage) -> CGImage? {
        guard let correction = measure(image) else { return nil }
        return apply(correction, to: image)
    }

    /// Measures the correction on a small copy of the photo. Gives nil when the photo does not need a correction.
    static func measure(_ image: CGImage) -> Correction? {
        let scale = min(1, 400 / Double(max(image.width, image.height)))
        let width = max(Int(Double(image.width) * scale), 10), height = max(Int(Double(image.height) * scale), 10)
        guard let small = Pixels(image, width: width, height: height) else { return nil }
        if colorSpread(small) < monoLimit {
            var histogram = [Int](repeating: 0, count: 256)
            var chroma = 0, count = 0
            small.forEachInterior { i in
                let r = Int(small.bytes[i]), g = Int(small.bytes[i + 1]), b = Int(small.bytes[i + 2])
                histogram[(r + g + b) / 3] += 1
                chroma += max(r, g, b) - min(r, g, b)
                count += 1
            }
            let table = levels(histogram)
            // A grey photo with a full range does not change.
            if change(table) < smallChange, chroma < count * smallChange { return nil }
            return .mono(table)
        }
        var histograms = [[Int]](repeating: [Int](repeating: 0, count: 256), count: 3)
        small.forEachInterior { i in
            for c in 0..<3 { histograms[c][Int(small.bytes[i + c])] += 1 }
        }
        let tables = histograms.map(levels)
        if tables.map(change).max()! < smallChange { return nil }
        return .color(tables)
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
