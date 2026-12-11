import AppKit
import Foundation
import Photos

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

    /// Adds each file to the library as a new photo, and to the album when there is one.
    /// The library keeps its own copy of each file.
    /// Gives the identifier of the new photo for each file, so that a click can show the photo in Photos.
    @discardableResult
    static func add(_ files: [URL], album title: String) async throws -> [URL: String] {
        try await check(album: title)
        let album = title.isEmpty ? nil : album(named: title)
        var placeholders: [PHObjectPlaceholder] = []
        try await PHPhotoLibrary.shared().performChanges {
            for file in files {
                let options = PHAssetResourceCreationOptions()
                options.originalFilename = file.lastPathComponent
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, fileURL: file, options: options)
                if let placeholder = request.placeholderForCreatedAsset { placeholders.append(placeholder) }
            }
            if let album {
                PHAssetCollectionChangeRequest(for: album)?.addAssets(placeholders as NSArray)
            }
        }
        return Dictionary(uniqueKeysWithValues: zip(files, placeholders.map(\.localIdentifier)))
    }

    /// Shows the photo in the Photos app.
    /// PhotoKit cannot do this, so the app sends an AppleScript command to Photos.
    /// The first command asks the user for the permission to control Photos.
    /// Gives false when Photos did not show the photo.
    static func show(_ identifier: String) async -> Bool {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = [
                "-e", "on run argv",
                "-e", "tell application \"Photos\"",
                "-e", "activate",
                "-e", "spotlight media item id (item 1 of argv)",
                "-e", "end tell",
                "-e", "end run",
                identifier,
            ]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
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
