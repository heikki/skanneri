import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum FileFormat: String, CaseIterable, Identifiable {
    case jpeg
    case tiff

    var id: String { rawValue }
    var fileExtension: String { self == .jpeg ? "jpg" : "tif" }
    var label: String { self == .jpeg ? "JPEG" : "TIFF" }
    var type: UTType { self == .jpeg ? .jpeg : .tiff }
}

enum Output {
    /// Cuts one box out of a scan and turns the box upright.
    static func crop(_ scan: ScanResult, to box: CropBox) -> CGImage? {
        let scale = Double(scan.dpi) / Double(Bed.unitsPerInch)
        let width = Int((box.size.width * scale).rounded())
        let height = Int((box.size.height * scale).rounded())
        guard width > 0, height > 0 else { return nil }
        let imageHeight = Double(scan.image.height)
        // The center in the coordinates of the context: origin at the bottom left, y up.
        let centerX = (box.center.x - Double(scan.area.x)) * scale
        let centerY = imageHeight - (box.center.y - Double(scan.area.y)) * scale
        let gray = scan.image.colorSpace?.model == .monochrome
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(gray ? CGColor(gray: 1, alpha: 1) : CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.translateBy(x: Double(width) / 2, y: Double(height) / 2)
        // A clockwise angle on the bed (y down) is a negative angle with y up, so rotate back by +angle.
        context.rotate(by: box.angle * .pi / 180)
        context.translateBy(x: -centerX, y: -centerY)
        context.draw(scan.image, in: CGRect(x: 0, y: 0, width: scan.image.width, height: scan.image.height))
        return context.makeImage()
    }

    /// Gives the name of the next file: the date and a number, for example 2026-12-09-0031.jpg.
    /// The number is one more than the highest number of the date in the folder, in any format. Each date starts at 0001.
    static func nextURL(folder: URL, format: FileFormat, date: Date = Date()) -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: date) + "-"
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        let highest = names.compactMap { name -> Int? in
            guard name.hasPrefix(day) else { return nil }
            let digits = name.dropFirst(day.count).prefix { $0.isASCII && $0.isNumber }
            return digits.count >= 4 ? Int(digits) : nil
        }.max() ?? 0
        var number = highest + 1
        var url: URL
        repeat {
            url = folder.appendingPathComponent(String(format: "%@%04d.%@", day, number, format.fileExtension))
            number += 1
        } while FileManager.default.fileExists(atPath: url.path)
        return url
    }

    /// Writes the image and gives back the file URL. The name has the date and the next free number.
    static func save(_ image: CGImage, dpi: Int, format: FileFormat, folder: URL, caption: String = "") throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = nextURL(folder: folder, format: format)
        try write(image, dpi: dpi, format: format, to: url, caption: caption)
        return url
    }

    /// Writes an image to a file. An existing file at the URL is replaced.
    /// A caption goes in the EXIF image description and in the IPTC caption.
    /// PhotoKit cannot set the caption of a photo. Photos reads the caption from these fields when it adds the file.
    static func write(_ image: CGImage, dpi: Int, format: FileFormat, to url: URL, caption: String = "") throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.type.identifier as CFString, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        var properties: [CFString: Any] = [
            kCGImagePropertyDPIWidth: dpi,
            kCGImagePropertyDPIHeight: dpi,
        ]
        var tiff: [CFString: Any] = [:]
        if format == .jpeg {
            properties[kCGImageDestinationLossyCompressionQuality] = 0.95
        } else {
            tiff[kCGImagePropertyTIFFCompression] = 5
        }
        let caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        if !caption.isEmpty {
            tiff[kCGImagePropertyTIFFImageDescription] = caption
            properties[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCCaptionAbstract: caption]
        }
        if !tiff.isEmpty { properties[kCGImagePropertyTIFFDictionary] = tiff }
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    }
}
