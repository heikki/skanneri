import CoreGraphics
import Foundation

/// Tests the handoff of scanned photos to Photos with a library that does not touch Photos.
/// Each check prints "ok" or "FAIL". The files go to a temporary folder.
/// Usage: tools/run.sh handoff-test
@main
enum HandoffTest {
    static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        if !condition { failures += 1 }
        print(condition ? "ok  " : "FAIL", name)
    }

    /// A small grey image.
    static func image() -> CGImage {
        let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
        return context.makeImage()!
    }

    /// A library that keeps the caption of each file that it gets, as Photos reads it when it adds the file.
    @MainActor final class FakeLibrary {
        var captions: [URL: String] = [:]
        var edits: [URL: Bool] = [:]
        var fails = false

        func add(_ photos: [PhotoLibrary.PendingPhoto], album: String) async throws -> [URL: String] {
            if fails { throw CocoaError(.fileWriteUnknown) }
            var ids: [URL: String] = [:]
            for photo in photos {
                captions[photo.shown] = Output.caption(of: photo.original)
                edits[photo.shown] = photo.edit.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
                ids[photo.shown] = UUID().uuidString
            }
            return ids
        }
    }

    @MainActor
    static func makeHandoff(_ defaults: UserDefaults, _ folder: URL, _ library: FakeLibrary) -> PhotoHandoff {
        let handoff = PhotoHandoff(defaults: defaults, folder: folder.appendingPathComponent("Odottavat"))
        handoff.library = library.add
        handoff.onProblem = { title, text in check(false, "no problem: \(title) \(text)") }
        return handoff
    }

    @MainActor
    static func main() async throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent("handoff-test-\(UUID().uuidString)")
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: folder) }
        let suite = "local.skanneri.handoff-test"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        func save() throws -> URL {
            try Output.save(image(), dpi: 300, format: .jpeg, folder: folder)
        }

        // A photo without a correction goes to the library as it is, with the caption that the user wrote.
        let library = FakeLibrary()
        var handoff = makeHandoff(defaults, folder, library)
        let plain = try save()
        try await handoff.accept([plain], keepsFiles: true)
        check(handoff.waiting == [PhotoLibrary.PendingPhoto(shown: plain, original: plain)], "a plain photo waits as itself")
        check(handoff.caption(of: plain) == "", "a new photo has an empty caption")
        handoff.setCaption("  Mökki 1962 ", of: plain)
        check(handoff.caption(of: plain) == "Mökki 1962", "the caption is trimmed")
        try await handoff.send(album: "")
        check(library.captions[plain] == "Mökki 1962", "the library reads the caption from the file")
        check(handoff.waiting.isEmpty, "a sent photo stops waiting")
        check(handoff.isInLibrary(plain) && !handoff.canEditCaption(plain), "a sent photo keeps its caption")
        check(manager.fileExists(atPath: plain.path), "the folder keeps the file of a sent photo")

        // The folder keeps the corrected photo, so the library gets a copy of the original and the correction as an edit.
        let corrected = try save()
        try await handoff.accept([corrected], edits: [corrected: image()], keepsFiles: true)
        let photo = handoff.waiting.first
        check(photo?.original != corrected && photo?.edit != nil, "a corrected photo waits as a copy and an edit")
        handoff.setCaption("Kesä", of: corrected)
        var sentDuringLeave: Set<URL> = []
        try await handoff.send(album: "Skanneri") { sent in sentDuringLeave = sent }
        check(sentDuringLeave == [corrected], "the strip learns which photos leave")
        check(library.captions[corrected] == "Kesä", "the copy of the original gets the caption")
        check(library.edits[corrected] == true, "the library gets the edit")
        check(Output.caption(of: corrected) == "Kesä", "the shown file gets the caption")
        check(photo.map { !manager.fileExists(atPath: $0.original.path) } == true, "the copy goes after the send")
        check(photo?.edit.map { !manager.fileExists(atPath: $0.path) } == true, "the edit goes after the send")

        // Only Photos keeps the photo, so the shown file is the original.
        let only = try save()
        try await handoff.accept([only], edits: [only: image()], keepsFiles: false)
        check(handoff.waiting.first?.original == only && handoff.waiting.first?.edit != nil,
              "without the folder, the original is the shown file")

        // A failed send keeps the photos waiting.
        library.fails = true
        do {
            try await handoff.send(album: "")
            check(false, "a failed send throws")
        } catch {
            check(handoff.waiting.count == 1 && !handoff.sending, "a failed send keeps the photos waiting")
        }

        // The waiting photos stay over a restart. A photo whose file is gone does not wait.
        handoff = makeHandoff(defaults, folder, library)
        check(handoff.waiting.map(\.shown) == [only], "the waiting photos stay over a restart")
        try manager.removeItem(at: only)
        handoff = makeHandoff(defaults, folder, library)
        check(handoff.waiting.isEmpty, "a photo without its file does not wait")

        print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
        if failures > 0 { exit(1) }
    }
}
