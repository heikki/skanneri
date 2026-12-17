import CoreGraphics
import Foundation
import ImageIO

/// Tests the scan of a page with the simulated scanner: the window, the blocks, the cut photos, the corrections, the handoff
/// and the check for glitch lines.
/// The page is made up: a white bed with a red photo and a blue photo. Each check prints "ok" or "FAIL".
/// Usage: tools/run.sh page-scan-test
@main
enum PageScanTest {
    nonisolated(unsafe) static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        if !condition { failures += 1 }
        print(condition ? "ok  " : "FAIL", name)
    }

    /// A 75 dpi image of the whole bed with a coloured rectangle for each box.
    /// Each rectangle has a lighter rectangle of half its size in its middle, so a correction has levels to stretch.
    static func bed(_ photos: [(CropBox, CGColor)]) -> CGImage {
        let scale = 75.0 / Double(Bed.unitsPerInch)
        let width = Int(Double(Bed.width) * scale), height = Int(Double(Bed.height) * scale)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (box, color) in photos {
            // The context has y up, and the bed has y down.
            func rect(_ part: Double) -> CGRect {
                CGRect(x: (box.center.x - box.size.width * part / 2) * scale,
                       y: Double(height) - (box.center.y + box.size.height * part / 2) * scale,
                       width: box.size.width * part * scale, height: box.size.height * part * scale)
            }
            context.setFillColor(color)
            context.fill(rect(1))
            let c = color.components!
            context.setFillColor(CGColor(red: c[0] / 2 + 0.5, green: c[1] / 2 + 0.5, blue: c[2] / 2 + 0.5, alpha: 1))
            context.fill(rect(0.5))
        }
        return context.makeImage()!
    }

    /// The colour at the middle of an image file, from 0 to 255.
    static func middle(of file: URL) -> (Int, Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    static func size(of file: URL) -> (Int, Int)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return (image.width, image.height)
    }

    @MainActor
    static func main() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("page-scan-test-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let suite = "local.skanneri.page-scan-test"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        // A faded red photo of 4 x 3 inches and a blue photo of 3 x 5 inches.
        let red = CropBox(center: CGPoint(x: 3000, y: 2500), size: CGSize(width: 4800, height: 3600))
        let blue = CropBox(center: CGPoint(x: 7000, y: 8000), size: CGSize(width: 3600, height: 6000))
        let page = bed([(red, CGColor(red: 0.7, green: 0.45, blue: 0.4, alpha: 1)),
                        (blue, CGColor(red: 0.1, green: 0.1, blue: 0.8, alpha: 1))])
        let scanner = SimulatedScanner(preview: page, blocks: 4, blockTime: .zero)

        // The app asks for the window of the page scan. It holds both photos and the margin, on the grid of the scanner.
        guard let area = PageScan.window(for: [red, blue]) else {
            check(false, "two boxes give a window")
            exit(1)
        }
        let wanted = red.bounds.union(blue.bounds).expanded(by: BedRect.edgeMargin)
        check(area.x <= wanted.x && area.y <= wanted.y && area.x + area.width >= wanted.x + wanted.width
              && area.y + area.height >= wanted.y + wanted.height, "the window holds the boxes and the margin")
        check(ScannerClient.window(for: area).area == area, "the scanner reads the same window, so the read line agrees")
        check(PageScan.window(for: []) == nil, "no boxes give no window")
        final class Counts: @unchecked Sendable { var progress: [Int] = []; var partials = 0 }
        let counts = Counts()
        let result = try await scanner.scan(ScanRequest(dpi: 150, mode: .color, area: area),
                                            progress: { lines, _ in counts.progress.append(lines) },
                                            partial: { _ in counts.partials += 1 })
        check(result.area == area, "the scanner reads the asked window")
        check(result.area.x <= area.x && result.area.y <= area.y
              && result.area.x + result.area.width >= area.x + area.width
              && result.area.y + result.area.height >= area.y + area.height, "the window holds the asked area")
        check(result.image.width == result.area.width * 150 / Bed.unitsPerInch, "the image has the asked resolution")
        check(counts.progress.count == 4 && counts.progress.last == result.image.height, "the scanner sends four blocks")
        check(counts.partials == 3, "each block before the last gives the image so far")

        // The folder and Photos both get the photos. The red photo has a correction, the blue photo has none.
        let handoff = PhotoHandoff(defaults: defaults, folder: folder.appendingPathComponent("Odottavat"))
        handoff.library = { _, _ in [:] }
        let saved = try await PageScan.save(result, boxes: [red, blue], turns: QuarterTurns(1), kinds: [red.id: .color],
                                            format: .jpeg, folder: folder, destination: .both, handoff: handoff)
        let redFile = saved.files[red.id], blueFile = saved.files[blue.id]
        check(redFile != nil && blueFile != nil && redFile != blueFile, "each box gets its own file")
        // A quarter turn swaps the sides. 4 x 3 inches at 150 dpi is 600 x 450 pixels.
        check(redFile.flatMap(size) .map { $0 == (450, 600) } == true, "the red photo is turned and has the size of its box")
        check(blueFile.flatMap(size).map { $0 == (750, 450) } == true, "the blue photo is turned and has the size of its box")
        if let (r, g, b) = blueFile.flatMap(middle) {
            check(b > r + 60 && b > g + 60, "the blue photo shows its own colour")
        } else {
            check(false, "the blue photo can be read")
        }
        check(saved.edits[redFile!] != nil && saved.edits[blueFile!] == nil, "only the red photo has a correction")
        let waitingRed = handoff.waiting.first { $0.shown == redFile }
        let waitingBlue = handoff.waiting.first { $0.shown == blueFile }
        check(handoff.waiting.count == 2, "both photos wait for Photos")
        check(waitingRed.map { $0.original != redFile && $0.edit != nil } == true,
              "the red photo waits as a copy of the original and an edit")
        check(waitingBlue.map { $0.original == blueFile && $0.edit == nil } == true, "the blue photo waits as itself")
        if let copy = waitingRed?.original, let file = redFile, let original = middle(of: copy), let shown = middle(of: file) {
            check(original != shown, "the folder has the corrected photo and the copy for Photos has the original")
        } else {
            check(false, "the red files can be read")
        }

        // The seam check looks inside the saved photos of the raw scan. The made-up page has no glitch line.
        let log = folder.appendingPathComponent("scans.log")
        let seams = await PageScan.checkSeams(result, boxes: [red, blue], files: saved.files, log: log)
        check(seams.isEmpty, "the clean page has no glitch line")
        // The log is written off the main thread.
        try? await Task.sleep(for: .milliseconds(500))
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        check(text.contains("scan 150 dpi") && text.contains("no lines"), "the scan log names the scan and its lines")

        // A line of the raw scan names the photos whose rows it crosses.
        let row = Int(((red.center.y) - Double(result.area.y)) * result.scale)
        let line = SeamCheck.Seam(row: row, angle: 0, strength: 5, score: 8)
        check(SeamCheck.boxes(crossedBy: line, of: [red, blue], scan: result).map(\.id) == [red.id],
              "a line through the middle of the red photo crosses only the red photo")
        let inside = SeamCheck.inside(red, scan: result)
        let center = result.pixel(red.center)
        check(inside.contains(center) && inside.width < red.size.width * result.scale,
              "the inside of the red photo is around its center and smaller than the photo")

        print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
        if failures > 0 { exit(1) }
    }
}
