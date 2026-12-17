import CoreGraphics

/// The scanner paints a white frame of about 2 mm along each edge of an image.
enum ScannerFrame {
    /// The image with the frame cut away. The frame pixels become clear, so the canvas background shows there.
    /// A side counts as frame while its whole row is almost pure white, up to 3 mm in.
    /// In a preview in progress, the lower edge is the scan line, so it has no frame.
    static func hidden(in image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 20, height > 20 else { return nil }
        let rowBytes = width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        let made = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = buffer.bindMemory(to: UInt8.self)
            // The pixels per millimetre follow from the width of the bed.
            let limit = Int(Double(width) / (Double(Bed.width) / Double(Bed.unitsPerInch) * 25.4) * 3)
            func white(_ indices: [Int]) -> Bool {
                var sum = 0
                for index in indices {
                    // A part that the scanner has not read yet is clear, and it is not frame.
                    guard bytes[index + 3] == 255 else { return false }
                    sum += Int(bytes[index]) + Int(bytes[index + 1]) + Int(bytes[index + 2])
                }
                return sum >= indices.count * 3 * 250
            }
            // A preview in progress is clear below the rows that the scanner has read.
            // The side columns then count only the rows read so far.
            let read = (0..<height).first { bytes[$0 * rowBytes + 3] != 255 } ?? height
            guard read > 20 else { return image }
            func row(_ y: Int) -> [Int] { (0..<width).map { y * rowBytes + $0 * 4 } }
            func column(_ x: Int) -> [Int] { (0..<read).map { $0 * rowBytes + x * 4 } }
            func depth(_ line: (Int) -> [Int]) -> Int {
                var count = 0
                while count < limit, white(line(count)) { count += 1 }
                return count
            }
            func clear(_ indices: [Int]) {
                for index in indices {
                    for channel in 0..<4 { bytes[index + channel] = 0 }
                }
            }
            let top = depth(row)
            let bottom = read == height ? depth { row(height - 1 - $0) } : 0
            let left = depth(column)
            let right = depth { column(width - 1 - $0) }
            guard top + bottom + left + right > 0 else { return image }
            for y in 0..<top { clear(row(y)) }
            for y in 0..<bottom { clear(row(height - 1 - y)) }
            for x in 0..<left { clear(column(x)) }
            for x in 0..<right { clear(column(width - 1 - x)) }
            return context.makeImage()
        }
        return made
    }
}
