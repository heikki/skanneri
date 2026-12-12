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

    /// Reads the caption of a file. A file without a caption gives an empty text.
    static func caption(of url: URL) -> String {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return "" }
        let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        return iptc?[kCGImagePropertyIPTCCaptionAbstract] as? String
            ?? tiff?[kCGImagePropertyTIFFImageDescription] as? String ?? ""
    }

    /// Writes a new caption in a saved file. The photo loses no quality: a JPEG file keeps its image data as it is.
    static func setCaption(_ caption: String, of url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let type = CGImageSourceGetType(source),
              let metadata = CGImageSourceCopyMetadataAtIndex(source, 0, nil).flatMap(CGImageMetadataCreateMutableCopy)
        else { throw CocoaError(.fileReadCorruptFile) }
        let caption = caption.trimmingCharacters(in: .whitespacesAndNewlines) as CFString
        // ImageIO keeps the caption also in the XMP description, which has a text for each language.
        // A plain text in place of that list breaks the tag, so the old tag goes first. ImageIO then makes a new one.
        // A file without an EXIF or IPTC caption gets only the XMP description.
        CGImageMetadataRemoveTagWithPath(metadata, nil, "dc:description" as CFString)
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyTIFFDictionary, kCGImagePropertyTIFFImageDescription, caption)
        CGImageMetadataSetValueMatchingImageProperty(
            metadata, kCGImagePropertyIPTCDictionary, kCGImagePropertyIPTCCaptionAbstract, caption)
        // The app writes a new file next to the old one and then puts it in the place of the old one.
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString)-\(url.lastPathComponent)")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, type, 1, nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        if type as String == UTType.tiff.identifier {
            // ImageIO does not change the EXIF and IPTC fields of a TIFF file in place. A TIFF file has no loss,
            // so the app writes the image again with all fields. The old XMP stays out, so no field keeps the old caption.
            var properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
            var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            tiff[kCGImagePropertyTIFFImageDescription] = caption
            tiff[kCGImagePropertyTIFFCompression] = 5
            properties[kCGImagePropertyTIFFDictionary] = tiff
            var iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
            iptc[kCGImagePropertyIPTCCaptionAbstract] = caption
            properties[kCGImagePropertyIPTCDictionary] = iptc
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw CocoaError(.fileReadCorruptFile) }
            CGImageDestinationAddImage(destination, image, properties as CFDictionary)
            guard CGImageDestinationFinalize(destination) else {
                try? FileManager.default.removeItem(at: temporary)
                throw CocoaError(.fileWriteUnknown)
            }
        } else {
            let options: [CFString: Any] = [
                kCGImageDestinationMetadata: metadata,
                kCGImageDestinationMergeMetadata: true,
            ]
            var error: Unmanaged<CFError>?
            guard CGImageDestinationCopyImageSource(destination, source, options as CFDictionary, &error) else {
                try? FileManager.default.removeItem(at: temporary)
                throw error?.takeRetainedValue() ?? CocoaError(.fileWriteUnknown)
            }
        }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: temporary)
    }
}
