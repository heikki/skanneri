import CoreGraphics
import Foundation
import Observation

/// The way of the scanned photos from the scan to the Photos library.
/// A scan gives its saved files to `accept`. The photos then wait, so the user can write their captions.
/// `send` gives the waiting photos to the library. The list of waiting photos stays over a restart of the app.
/// This module keeps the rules of the handoff:
/// - The caption goes in each file of a photo before the library reads the file.
/// - When the folder keeps the corrected photo, the library gets a copy of the original and the correction as an edit.
/// - After the library has the photos, only the files that waited for the library go.
/// - A photo in the library keeps its caption, because the library read the caption when it got the photo.
@MainActor
@Observable
final class PhotoHandoff {
    /// The scanned photos that wait to go to the library, in the order of the scans.
    private(set) var waiting: [PhotoLibrary.PendingPhoto] = [] {
        didSet { defaults.set(try? JSONEncoder().encode(waiting), forKey: Self.waitingKey) }
    }
    /// True while the waiting photos go to the library.
    private(set) var sending = false

    /// Adds photos to the library and gives the identifier of each new photo by its shown file.
    /// The app uses PhotoKit. The test copy of the app and the tests put a step here that does not touch the library.
    @ObservationIgnored var library: ([PhotoLibrary.PendingPhoto], String) async throws -> [URL: String] = PhotoLibrary.add
    /// Checks the permission and the album. The test copy of the app and the tests put a step here that does not touch the library.
    @ObservationIgnored var checkLibrary: (String) async throws -> Void = PhotoLibrary.check
    /// Tells the user about a problem: a title and a text. The handoff does not stop at a problem.
    @ObservationIgnored var onProblem: (String, String) -> Void = { _, _ in }

    private let defaults: UserDefaults
    /// The folder for the copies of the originals and for the corrected images that go to the library as edits.
    private let folder: URL
    /// The identifier of the photo in the library for each shown file that the library got in this session.
    private var libraryIDs: [URL: String] = [:]
    /// The caption of each file, so that a caption field does not read the file again.
    /// A view reads a caption and can fill this cache, so the macro does not observe it.
    /// `caption(of:)` and `setCaption(_:of:)` tell the views about the reads and the changes.
    @ObservationIgnored private var captions: [URL: String] = [:]
    /// The writes of captions in files, one after the other. The library gets a file only after its caption is written.
    @ObservationIgnored private var captionWork: Task<Void, Never>?

    static let waitingKey = "waitingPhotos"

    /// Reads the waiting photos of the last session. A photo whose file is gone does not wait.
    init(defaults: UserDefaults = .standard, folder: URL = PhotoLibrary.waitingFolder) {
        self.defaults = defaults
        self.folder = folder
        let stored = defaults.data(forKey: Self.waitingKey)
            .flatMap { try? JSONDecoder().decode([PhotoLibrary.PendingPhoto].self, from: $0) } ?? []
        waiting = stored.filter { FileManager.default.fileExists(atPath: $0.original.path) }
    }

    /// Checks the permission and the album before a scan, so that a problem does not waste a scan.
    func check(album: String) async throws {
        try await checkLibrary(album)
    }

    /// Makes the saved files of a scan wait for the library.
    /// `edits` has the corrected image of each file that has a correction.
    /// When `keepsFiles` is true, the folder gets the corrected photo after this, so the library gets a copy of the original.
    /// Each file starts with an empty caption.
    func accept(_ files: [URL], edits: [URL: CGImage] = [:], keepsFiles: Bool) async throws {
        let folder = folder
        let pending = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return try files.map { file -> PhotoLibrary.PendingPhoto in
                var photo = PhotoLibrary.PendingPhoto(shown: file, original: file)
                if let image = edits[file] {
                    let edit = folder.appendingPathComponent(UUID().uuidString + ".jpg")
                    if PhotoLibrary.writeJPEG(image, to: edit) { photo.edit = edit }
                    if keepsFiles {
                        photo.original = folder.appendingPathComponent(UUID().uuidString + "-" + file.lastPathComponent)
                        try FileManager.default.copyItem(at: file, to: photo.original)
                    }
                }
                return photo
            }
        }.value
        withMutation(keyPath: \.captions) { for file in files { captions[file] = "" } }
        waiting.append(contentsOf: pending)
    }

    /// The caption of a saved photo.
    func caption(of file: URL) -> String {
        access(keyPath: \.captions)
        if let caption = captions[file] { return caption }
        let caption = Output.caption(of: file)
        captions[file] = caption
        return caption
    }

    /// Gives a saved photo a new caption. The caption goes in the shown file and in the copy of the original that waits.
    /// The caption goes in the file also when only the library keeps the photo, so Quick Look and the field show it.
    /// The write runs in the background. `send` waits for it.
    func setCaption(_ caption: String, of file: URL) {
        let caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard caption != self.caption(of: file) else { return }
        withMutation(keyPath: \.captions) { captions[file] = caption }
        let files = [file] + waiting.filter { $0.shown == file && $0.original != file }.map(\.original)
        let previous = captionWork
        captionWork = Task {
            await previous?.value
            do {
                try await Task.detached(priority: .userInitiated) {
                    for file in files { try Output.setCaption(caption, of: file) }
                }.value
            } catch {
                onProblem("Kuvatekstiä ei tallennettu kuvaan \(file.lastPathComponent)", error.localizedDescription)
            }
        }
    }

    /// True when the user can still change the caption of a saved photo.
    func canEditCaption(_ file: URL) -> Bool {
        !isInLibrary(file)
    }

    /// True when the library got the photo of the file in this session.
    func isInLibrary(_ file: URL) -> Bool {
        libraryIDs[file] != nil
    }

    /// The identifier of the photo of the file in the library, or nil when the library did not get it in this session.
    func libraryID(of file: URL) -> String? {
        libraryIDs[file]
    }

    /// Gives the waiting photos to the library, into the album. An empty album name means no album.
    /// The captions are written first. A second call waits for the first.
    /// `leaving` gets the shown files after the library has them and before they stop waiting.
    /// The photos that do not go to the library keep waiting, and the error comes back.
    func send(album: String, leaving: (Set<URL>) async -> Void = { _ in }) async throws {
        while sending { try? await Task.sleep(for: .milliseconds(50)) }
        await captionWork?.value
        guard !waiting.isEmpty else { return }
        let photos = waiting
        sending = true
        defer { sending = false }
        let ids = try await library(photos, album)
        libraryIDs.merge(ids) { _, new in new }
        await leaving(Set(photos.map(\.shown)))
        waiting.removeAll { photos.contains($0) }
        // The library keeps its own copies, so the files that only waited for the library go.
        for photo in photos {
            if let edit = photo.edit { try? FileManager.default.removeItem(at: edit) }
            if photo.original != photo.shown { try? FileManager.default.removeItem(at: photo.original) }
        }
    }
}
