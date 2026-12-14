import CoreGraphics
import Foundation

/// A scanner that reads a saved preview of the whole bed. Nothing talks to the real scanner.
/// It cuts the asked window out of the preview at the asked resolution.
/// It sends the image in blocks with a pause between them, as the real scanner does.
/// The test copy of the app and the tools use it.
struct SimulatedScanner: Scanner {
    /// An image of the whole bed, for example a preview that the app saved.
    var preview: CGImage
    var blocks = 12
    /// The time between two blocks.
    var blockTime: Duration = .milliseconds(800)

    func modelName() async throws -> String {
        "Simuloitu skanneri"
    }

    func scan(_ request: ScanRequest, progress: @escaping @Sendable (Int, Int) -> Void,
              partial: (@Sendable (CGImage) -> Void)?) async throws -> ScanResult {
        // The real scanner reads a window on a grid, so the simulated scanner uses the same window.
        let window = ScannerClient.window(for: request.area).area
        guard let image = Self.cut(preview, to: window, dpi: request.dpi) else { throw ScannerError.badImage }
        let height = image.height
        for block in 1...max(blocks, 1) {
            try await Task.sleep(for: blockTime)
            let lines = height * block / max(blocks, 1)
            progress(lines, height)
            if let partial, lines < height, let part = Self.top(of: image, lines: lines) { partial(part) }
        }
        return ScanResult(image: image, area: window, dpi: request.dpi)
    }

    /// The window of the bed at the resolution, cut from an image of the whole bed.
    static func cut(_ bed: CGImage, to window: BedRect, dpi: Int) -> CGImage? {
        let scale = Double(dpi) / Double(Bed.unitsPerInch)
        let width = Int((Double(window.width) * scale).rounded())
        let height = Int((Double(window.height) * scale).rounded())
        guard width > 0, height > 0, bed.width > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        // The width of the image is the width of the bed. The context has y up, so the top of the bed is at the top.
        let bedScale = Double(Bed.width) / Double(bed.width) * scale
        let drawnHeight = Double(bed.height) * bedScale
        let rect = CGRect(x: -Double(window.x) * scale, y: Double(height) + Double(window.y) * scale - drawnHeight,
                          width: Double(bed.width) * bedScale, height: drawnHeight)
        context.draw(bed, in: rect)
        return context.makeImage()
    }

    /// The top lines of the image at the top of a clear image of the same size.
    static func top(of image: CGImage, lines: Int) -> CGImage? {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.clip(to: CGRect(x: 0, y: image.height - lines, width: image.width, height: lines))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()
    }
}
