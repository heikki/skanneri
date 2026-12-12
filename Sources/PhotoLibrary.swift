import AppKit
import Foundation
import ImageIO
import Photos
import UniformTypeIdentifiers

/// The place where a scan puts its photos.
enum Destination: String, CaseIterable, Identifiable {
    case folder
    case photos
    case both

    var id: String { rawValue }

    var label: String {
        switch self {
        case .folder: "Kansioon"
        case .photos: "Kuviin"
        case .both: "Molempiin"
        }
    }

    /// True when the photos stay as files in the chosen folder.
    var keepsFiles: Bool { self != .photos }
    /// True when the photos go to the Photos library.
    var addsToPhotos: Bool { self != .folder }
}

enum PhotoLibraryError: LocalizedError {
    case denied
    case noAlbum(String)

    var errorDescription: String? {
        switch self {
        case .denied:
            "Skannerilla ei ole lupaa Kuviin. Salli se kohdassa Järjestelmäasetukset > Tietosuoja ja turvallisuus > Kuvat."
        case .noAlbum(let title):
            "Albumia ”\(title)” ei ole järjestelmän kuvakirjastossa. Luo se tai valitse toinen albumi asetuksista."
        }
    }
}

/// Adds files to the system Photos library.
/// PhotoKit sees only the system library. To use another library, choose it as the system library in the settings of Photos.
/// Without an album the app asks only for the permission to add photos.
/// An album needs the permission to read the library, because the app must find the album.
enum PhotoLibrary {
    /// Asks for the permission when the user did not answer yet. Gives true when the app has the permission.
    static func requestAccess(readWrite: Bool) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: readWrite ? .readWrite : .addOnly)
        return status == .authorized || status == .limited
    }

    /// The names of the albums that the user made in the system library, in alphabetical order.
    static func albumTitles() -> [String] {
        let result = PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: nil)
        var titles: [String] = []
        result.enumerateObjects { album, _, _ in
            if let title = album.localizedTitle { titles.append(title) }
        }
        return Array(Set(titles)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Finds the album by its name in the system library.
    /// The app keeps the name and not the identifier, because the user can choose another system library with the same albums.
    static func album(named title: String) -> PHAssetCollection? {
        let options = PHFetchOptions()
        options.predicate = NSPredicate(format: "localizedTitle == %@", title)
        options.fetchLimit = 1
        return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: options).firstObject
    }

    /// Makes a new album in the system library.
    static func createAlbum(named title: String) async throws {
        guard await requestAccess(readWrite: true) else { throw PhotoLibraryError.denied }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: title)
        }
    }

    /// Checks the permission and the album before a scan, so that a problem does not waste a scan.
    /// An empty name means no album.
    static func check(album title: String) async throws {
        guard await requestAccess(readWrite: !title.isEmpty) else { throw PhotoLibraryError.denied }
        if !title.isEmpty, album(named: title) == nil { throw PhotoLibraryError.noAlbum(title) }
    }

    /// The identifier of the edit that restores a faded photo. Photos keeps it with the edit.
    static let restoreFormat = "local.skanneri.fade-restore"

    /// Adds each file to the library as a new photo, and to the album when there is one.
    /// The library keeps its own copy of each file.
    /// A file with an edited image gets the image as an edit of the photo. The file stays the original.
    /// Photos then shows the edited image, and "Revert to Original" in Photos gives back the file.
    /// Gives the identifier of the new photo for each file, so that a click can show the photo in Photos.
    @discardableResult
    static func add(_ files: [URL], album title: String, edits: [URL: CGImage] = [:]) async throws -> [URL: String] {
        try await check(album: title)
        let album = title.isEmpty ? nil : album(named: title)
        var placeholders: [PHObjectPlaceholder] = []
        try await PHPhotoLibrary.shared().performChanges {
            for file in files {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = file.lastPathComponent
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: file, options: options)
                guard let placeholder = request.placeholderForCreatedAsset else { continue }
                placeholders.append(placeholder)
                if let edited = edits[file] {
                    let output = PHContentEditingOutput(placeholderForCreatedAsset: placeholder)
                    // If the app cannot write the edit, the photo stays without an edit.
                    if writeJPEG(edited, to: output.renderedContentURL) {
                        output.adjustmentData = PHAdjustmentData(
                            formatIdentifier: restoreFormat, formatVersion: "1",
                            data: Data("Haalistuneet värit korjattu".utf8))
                        request.contentEditingOutput = output
                    }
                }
            }
            if let album {
                PHAssetCollectionChangeRequest(for: album)?.addAssets(placeholders as NSArray)
            }
        }
        return Dictionary(uniqueKeysWithValues: zip(files, placeholders.map(\.localIdentifier)))
    }

    /// Writes the image as a JPEG file for an edit in Photos.
    private static func writeJPEG(_ image: CGImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }

    /// The reason why Photos cannot show a photo.
    enum ShowProblem {
        /// The system photo library does not have the photo any more. The user deleted it.
        case deleted
        /// The system photo library has the photo, but Photos has another library open.
        case otherLibraryOpen
        /// The app cannot control Photos. The text is the error from AppleScript.
        case noControl(String)
    }

    /// Shows the photo in the Photos app, and returns the problem when Photos cannot show it.
    /// PhotoKit cannot do this, so the app sends an AppleScript command to Photos.
    /// The first command asks the user for the permission to control Photos.
    /// PhotoKit sees only the system photo library, and AppleScript sees only the library that is open in Photos.
    /// The two answers together tell why Photos cannot show the photo.
    /// The script looks for the photo first. Photos comes to the front only when the photo is there.
    static func show(_ identifier: String) async -> ShowProblem? {
        await Task.detached(priority: .userInitiated) { () -> ShowProblem? in
            // Without the read permission PhotoKit finds no photos. Then the app cannot know if the photo is deleted.
            if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized,
               PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil).count == 0 {
                return .deleted
            }
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = [
                "-e", "on run argv",
                "-e", "tell application \"Photos\"",
                "-e", "try",
                "-e", "set found to media item id (item 1 of argv)",
                "-e", "get id of found",
                "-e", "on error number -1728",
                "-e", "return \"missing\"",
                "-e", "end try",
                "-e", "activate",
                "-e", "spotlight found",
                "-e", "end tell",
                "-e", "return \"ok\"",
                "-e", "end run",
                identifier,
            ]
            let output = Pipe()
            let errors = Pipe()
            process.standardOutput = output
            process.standardError = errors
            do {
                try process.run()
            } catch {
                return .noControl(error.localizedDescription)
            }
            let answer = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            if answer.trimmingCharacters(in: .whitespacesAndNewlines) == "missing" { return .otherLibraryOpen }
            if process.terminationStatus != 0 {
                return .noControl(message.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            return nil
        }.value
    }

    /// Sets the caption of a photo in Photos. PhotoKit cannot do this, so the app sends an AppleScript command to Photos.
    /// Photos does not come to the front. Gives the error text of AppleScript, or nil when the command worked.
    static func setCaption(_ caption: String, of identifier: String) async -> String? {
        await Task.detached(priority: .userInitiated) { () -> String? in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = [
                "-e", "on run argv",
                "-e", "tell application \"Photos\" to set description of media item id (item 1 of argv) to (item 2 of argv)",
                "-e", "end run",
                identifier, caption,
            ]
            let errors = Pipe()
            process.standardOutput = FileHandle.nullDevice
            process.standardError = errors
            do {
                try process.run()
            } catch {
                return error.localizedDescription
            }
            let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            process.waitUntilExit()
            return process.terminationStatus == 0 ? nil : message.trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    /// Opens the Photos app.
    static func open() {
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") {
            NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    /// The folder for the files when only the library keeps the photos.
    /// The side bar and Quick Look need a file, so the app writes each photo here first.
    static var cacheFolder: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.skanneri/Kuvat", isDirectory: true)
    }

    /// Removes the files in the cache folder that are older than a week.
    static func cleanCache() {
        let manager = FileManager.default
        let limit = Date().addingTimeInterval(-7 * 24 * 3600)
        let files = (try? manager.contentsOfDirectory(
            at: cacheFolder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files {
            let date = (try? file.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let date, date < limit {
                try? manager.removeItem(at: file)
            }
        }
    }
}
