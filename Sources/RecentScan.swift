import CoreGraphics
import Foundation
import ImageIO

/// A saved image file and a small image of it.
struct RecentScan: Identifiable {
    var url: URL
    var thumbnail: CGImage?

    var id: URL { url }

    init(url: URL) {
        self.url = url
        thumbnail = Self.thumbnail(of: url)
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
