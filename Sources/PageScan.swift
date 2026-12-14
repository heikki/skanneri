import CoreGraphics
import Foundation

/// Cuts the photos of a page out of one scan and saves them.
/// The order of the steps is important:
/// 1. Each photo is saved as the scanner read it, turned as the user sees it.
/// 2. The correction of each photo comes from the scan, which is sharper than the preview.
/// 3. When Photos gets the photos, the handoff takes the files before the folder gets the corrected photos.
///    The handoff then copies the original for Photos.
/// 4. When the folder keeps the photos, the corrected photo replaces the file.
enum PageScan {
    struct Saved {
        /// The file of each box.
        var files: [CropBox.ID: URL]
        /// The corrected image of each file that has a correction. The strip shows it.
        var edits: [URL: CGImage]
    }

    /// Saves the photo of each box. `kinds` has the correction of each box. A box without a kind gets no correction.
    /// The files go to `folder`. `handoff` gets the files when the destination adds them to Photos.
    @MainActor
    static func save(_ scan: ScanResult, boxes: [CropBox], turns: QuarterTurns, kinds: [CropBox.ID: FadeRestore.Kind],
                     format: FileFormat, folder: URL, destination: Destination, handoff: PhotoHandoff) async throws -> Saved {
        var files: [CropBox.ID: URL] = [:]
        var images: [URL: (CGImage, FadeRestore.Kind)] = [:]
        for box in boxes {
            guard let cropped = Output.crop(scan, to: box), let image = turns.rotate(cropped) else {
                throw ScannerError.badImage
            }
            let url = try Output.save(image, dpi: scan.dpi, format: format, folder: folder)
            files[box.id] = url
            if let kind = kinds[box.id], kind != .off { images[url] = (image, kind) }
        }
        let edits = await Task.detached(priority: .userInitiated) {
            var edits: [URL: CGImage] = [:]
            for (file, (image, kind)) in images {
                if let restored = FadeRestore.restore(image, as: kind) { edits[file] = restored }
            }
            return edits
        }.value
        if destination.addsToPhotos {
            try await handoff.accept(boxes.compactMap { files[$0.id] }, edits: edits, keepsFiles: destination.keepsFiles)
        }
        if destination.keepsFiles {
            let dpi = scan.dpi
            try await Task.detached(priority: .userInitiated) {
                for (file, image) in edits {
                    try Output.write(image, dpi: dpi, format: format, to: file)
                }
            }.value
        }
        return Saved(files: files, edits: edits)
    }
}
