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
    /// The window that the scanner reads for the boxes, in bed units. Nil without boxes.
    /// The scanner paints a white frame on the edges of a window, so the window has a margin around the boxes.
    /// The scanner reads a window on a grid. This is that window, so the read line and the progress agree with the scanner.
    static func window(for boxes: [CropBox]) -> BedRect? {
        guard let first = boxes.first else { return nil }
        let area = boxes.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }.expanded(by: BedRect.edgeMargin)
        return ScannerClient.window(for: area).area
    }

    /// A glitch line in the raw scan and the files of the photos that it crosses.
    struct SeamReport {
        var seam: SeamCheck.Seam
        var files: [String]
    }

    /// Looks for glitch lines in the raw scan, before the photos are turned straight. The lines of a raw scan go
    /// straight across, so the check needs no angle. The check looks only at the insides of the boxes.
    /// With a log file, it writes the time of each block and the lines there.
    static func checkSeams(_ scan: ScanResult, boxes: [CropBox], files: [CropBox.ID: URL], log: URL?) async -> [SeamReport] {
        let reports = await Task.detached(priority: .utility) { () -> [SeamReport] in
            let regions = boxes.map { SeamCheck.inside($0, scan: scan) }.filter { !$0.isNull }
            return SeamCheck.find(in: scan.image, regions: regions).map { seam in
                let crossed = SeamCheck.boxes(crossedBy: seam, of: boxes, scan: scan)
                return SeamReport(seam: seam, files: crossed.compactMap { files[$0.id]?.lastPathComponent })
            }
        }.value
        if let log {
            Task.detached(priority: .utility) { ScanLog.write(scan, seams: reports.map { ($0.seam, $0.files) }, to: log) }
        }
        return reports
    }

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
