import CoreGraphics
import Foundation

/// Finds thin glitch lines across a scan.
/// Sometimes the scanner stops in the middle of a scan and starts again a little off. Then a thin line goes across
/// the image: one or two rows differ from the rows above and below them. The line shows best on sharp detail.
/// The check looks for a row that differs from the mean of the rows 2 above and 2 below it in many strips of
/// the image at the same time. A plain edge gives no signal: the check takes away half of the step across the edge.
enum SeamCheck {
    struct Seam: Equatable {
        /// The row of the line in the image, from the top.
        var row: Int
        /// The angle of the line in degrees. A raw scan has its lines at 0.
        var angle: Double
        /// The median strength of the line over the strips. A strip without a line gives about 1.
        var strength: Double
        /// The height of the line above the strongest normal rows of the same image. A real line gives 6 or more.
        var score: Double
    }

    /// The width of a strip in pixels.
    static let stripWidth = 256
    /// A line needs at least this score and this strength.
    static let minScore = 6.0
    static let minStrength = 3.0

    /// Finds the lines in the image. `regions` are the parts of the image to look at, in pixels from the top left.
    /// Use the insides of the photos, because the edges of a photo can look like a line. Without regions the check
    /// looks at all the image. `angles` are the angles in degrees to try.
    static func find(in image: CGImage, regions: [CGRect]? = nil, angles: [Double] = [0]) -> [Seam] {
        guard let gray = grayPixels(image) else { return [] }
        return find(gray: gray, width: image.width, height: image.height, regions: regions, angles: angles)
    }

    static func find(gray: [UInt8], width: Int, height: Int, regions: [CGRect]?, angles: [Double]) -> [Seam] {
        let strips = width / stripWidth
        guard strips >= 4, height > 40 else { return [] }
        let all = [CGRect(x: 0, y: 0, width: width, height: height)]
        let areas = (regions ?? all).map { $0.intersection(all[0]) }.filter { !$0.isEmpty }

        // The rows that each strip may use: the strip must lie fully inside a region.
        var active = [[Bool]](repeating: [Bool](repeating: false, count: height), count: strips)
        for strip in 0..<strips {
            let left = Double(strip * stripWidth)
            let right = left + Double(stripWidth)
            for area in areas where area.minX <= left && area.maxX >= right {
                let top = max(2, Int(area.minY.rounded(.up)))
                let bottom = min(height - 3, Int(area.maxY.rounded(.down)) - 1)
                if top <= bottom { for row in top...bottom { active[strip][row] = true } }
            }
        }

        // The line measure of each row in each strip.
        var measure = [[Float]](repeating: [Float](repeating: 0, count: height), count: strips)
        gray.withUnsafeBufferPointer { pixels in
            for strip in 0..<strips {
                let left = strip * stripWidth
                for row in 2..<(height - 2) where active[strip][row] {
                    let above = (row - 2) * width + left
                    let here = row * width + left
                    let below = (row + 2) * width + left
                    var sum = 0
                    for x in 0..<stripWidth {
                        let a = Int(pixels[above + x])
                        let b = Int(pixels[below + x])
                        let c = Int(pixels[here + x])
                        // Twice the values, so that all stays in integers.
                        let value = abs(2 * c - a - b) - abs(a - b)
                        if value > 0 { sum += value }
                    }
                    measure[strip][row] = Float(sum) / Float(2 * stripWidth)
                }
            }
        }

        // The strength: the measure against the median of the strip, at its highest within one row up or down.
        var strength = measure
        for strip in 0..<strips {
            let values = (0..<height).filter { active[strip][$0] }.map { measure[strip][$0] }
            guard !values.isEmpty else { continue }
            let median = values.sorted()[values.count / 2]
            for row in 0..<height {
                let low = max(0, row - 1)
                let high = min(height - 1, row + 1)
                var top: Float = 0
                for near in low...high where active[strip][near] { top = max(top, measure[strip][near]) }
                strength[strip][row] = top / (median + 0.1)
            }
        }

        // The line score along each angle: the median strength over the strips that the line crosses.
        var best: (line: [Double], angle: Double)?
        var bestTop = -1.0
        for angle in angles {
            let slope = tan(angle * .pi / 180)
            var line = [Double](repeating: 0, count: height)
            var values: [Float] = []
            values.reserveCapacity(strips)
            for row in 0..<height {
                values.removeAll(keepingCapacity: true)
                for strip in 0..<strips {
                    let x = (Double(strip) + 0.5) * Double(stripWidth) - Double(width) / 2
                    let at = row + Int((x * slope).rounded())
                    guard at >= 0, at < height, active[strip][at] else { continue }
                    values.append(strength[strip][at])
                }
                // A line must cross at least 4 strips.
                guard values.count >= 4 else { continue }
                values.sort()
                line[row] = Double(values[values.count / 2])
            }
            let top = line.max() ?? 0
            if top > bestTop {
                bestTop = top
                best = (line, angle)
            }
        }
        guard let best else { return [] }

        // The score compares a line with the strong normal rows of the same image.
        let rows = best.line.filter { $0 > 0 }.sorted()
        guard rows.count > 200 else { return [] }
        let middle = rows[rows.count / 2]
        let high = rows[Int(Double(rows.count - 1) * 0.995)]
        var seams: [Seam] = []
        var line = best.line
        while let top = line.indices.max(by: { line[$0] < line[$1] }), line[top] >= minStrength {
            let score = (line[top] - high) / (high - middle + 0.05)
            guard score >= minScore else { break }
            seams.append(Seam(row: top, angle: best.angle, strength: line[top], score: score))
            for row in max(0, top - 20)...min(height - 1, top + 20) { line[row] = 0 }
        }
        return seams.sorted { $0.row < $1.row }
    }

    /// The image as 8-bit gray pixels, rows from the top.
    static func grayPixels(_ image: CGImage) -> [UInt8]? {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? pixels : nil
    }

    /// The inside of a photo in the pixels of the scan, away from its edges.
    /// The box can be turned a little, so the inside is the largest upright rectangle inside the turned box,
    /// made smaller by 4 % on each side.
    static func inside(_ box: CropBox, scan: ScanResult) -> CGRect {
        let scale = Double(scan.dpi) / Double(Bed.unitsPerInch)
        let turn = abs(sin(box.angle * .pi / 180))
        let halfWidth = (box.size.width / 2 * 0.92 - turn * box.size.height / 2) * scale
        let halfHeight = (box.size.height / 2 * 0.92 - turn * box.size.width / 2) * scale
        guard halfWidth > 0, halfHeight > 0 else { return .null }
        let x = (box.center.x - Double(scan.area.x)) * scale
        let y = (box.center.y - Double(scan.area.y)) * scale
        return CGRect(x: x - halfWidth, y: y - halfHeight, width: 2 * halfWidth, height: 2 * halfHeight)
    }

    /// The boxes that a line crosses. A raw scan has its lines across the bed, so a line crosses a box
    /// when its row is inside the box.
    static func boxes(crossedBy seam: Seam, of boxes: [CropBox], scan: ScanResult) -> [CropBox] {
        let unitsPerPixel = Double(Bed.unitsPerInch) / Double(scan.dpi)
        let bedRow = Double(scan.area.y) + Double(seam.row) * unitsPerPixel
        return boxes.filter { box in
            let bounds = box.bounds
            return bedRow >= Double(bounds.y) && bedRow <= Double(bounds.y + bounds.height)
        }
    }
}

/// Writes a record of each scan to ~/Library/Logs/Skanneri/scans.log: the time of each block that the scanner sent,
/// and the glitch lines that the check found. Use the record to compare the lines with the pauses of the scanner.
enum ScanLog {
    static var url: URL {
        FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Logs/Skanneri/scans.log")
    }

    /// `seams` has each line and the files of the photos that it crosses.
    static func write(_ scan: ScanResult, seams: [(SeamCheck.Seam, [String])]) {
        let stamp = ISO8601DateFormatter().string(from: Date())
        var text = "\(stamp) scan \(scan.dpi) dpi, area x \(scan.area.x) y \(scan.area.y) "
            + "w \(scan.area.width) h \(scan.area.height), image \(scan.image.width) x \(scan.image.height)\n"
        // One line for each block: the first row, the rows, the bytes, the wait for the block and the time to read it.
        for block in scan.blocks {
            text += String(format: "  block row %d +%d, %d bytes, wait %.2f s (%d polls), read %.2f s\n",
                           block.firstRow, block.lines, block.bytes, block.wait, block.polls, block.read)
        }
        if seams.isEmpty { text += "  no lines\n" }
        for (seam, files) in seams {
            text += String(format: "  LINE row %d, strength %.1f, score %.1f: ", seam.row, seam.strength, seam.score)
                + (files.isEmpty ? "no photo" : files.joined(separator: ", ")) + "\n"
        }
        let manager = FileManager.default
        try? manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: url.path) { manager.createFile(atPath: url.path, contents: nil) }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data(text.utf8))
    }
}
