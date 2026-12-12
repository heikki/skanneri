import CoreGraphics
import Foundation
import ImageIO

/// A saved image file and a small image of it.
struct RecentScan: Identifiable {
    var url: URL
    var thumbnail: CGImage?

    var id: URL { url }

    /// An edited image, for example a photo with restored colours, gives the small image instead of the file.
    /// The edited image can also be in a file of its own.
    init(url: URL, edited: CGImage? = nil, editFile: URL? = nil) {
        self.url = url
        thumbnail = edited.flatMap(Self.thumbnail(of:)) ?? editFile.flatMap(Self.thumbnail(of:)) ?? Self.thumbnail(of: url)
    }

    /// Makes an image of at most 200 pixels from an image in memory.
    private static func thumbnail(of image: CGImage) -> CGImage? {
        let scale = min(1, 200 / Double(max(image.width, image.height)))
        let width = max(Int(Double(image.width) * scale), 1), height = max(Int(Double(image.height) * scale), 1)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// Makes an image of at most 200 pixels. A JPEG decodes at a reduced size, so this is fast.
    private static func thumbnail(of url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 200,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
