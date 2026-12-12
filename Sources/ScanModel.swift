import AppKit
import CoreGraphics
import Foundation
import Network
import SwiftUI

/// The state of the app: the settings, the preview, the crop boxes and the running job.
@MainActor
final class ScanModel: ObservableObject {
    @Published var preview: CGImage? {
        didSet {
            shownPreview = preview.flatMap(ScannerFrame.hidden) ?? preview
            updateRestoredPreview()
        }
    }
    /// The shown preview with the correction of faded colours in each box, as the photo rows choose it.
    /// Nil when the correction is off.
    @Published private(set) var restoredPreview: CGImage?
    /// The preview as the canvas shows it, without the white frame that the scanner paints on its edges.
    /// The detection uses `preview`, which keeps the frame.
    @Published private(set) var shownPreview: CGImage?
    @Published var boxes: [CropBox] = [] { didSet { updateRestoredPreview() } }
    /// The selected box lies on top. The preview shows its correction where it covers other boxes.
    /// Without a selection, a later box lies on top of an earlier box.
    @Published var selection: CropBox.ID? { didSet { if selection != oldValue { updateRestoredPreview() } } }
    /// The box under the pointer, in the preview or in the photo list. Both show it with a highlight.
    /// The hovered box lies on top for as long as the pointer is over it or its row.
    @Published var hovered: CropBox.ID? { didSet { if hovered != oldValue { updateRestoredPreview() } } }

    /// The boxes from the bottom to the top. A later box lies on a earlier box.
    /// The hovered box lies on top of these, and the selected box on top of all.
    var stackOrder: [CropBox] {
        let raised = busy ? nil : hovered
        func rank(_ box: CropBox) -> Int { box.id == selection ? 2 : box.id == raised ? 1 : 0 }
        return boxes.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }
    /// The undo manager of the window. The window sets it when it opens.
    weak var undoManager: UndoManager?
    @Published var status = ""
    /// The step that the status text belongs to. The side bar shows the text in that step.
    @Published var statusStep: Step?
    /// The step that the scanner works on now.
    @Published var running: Step?
    @Published var settingsOpen = false

    enum Step {
        case connection, preview, scan
    }
    @Published var progress: Double? {
        didSet {
            if let progress { smoother.set(progress) } else { smoother.reset() }
        }
    }
    /// The scanner sends its image in blocks, so `progress` moves in steps.
    /// The views draw the read line from this smoother, which moves at an even speed between the steps.
    let smoother = ProgressSmoother()
    @Published var busy = false
    @Published var discovered: [String] = []
    /// The files that this session saved, newest first, with small images for the side bar.
    @Published var recent: [RecentScan] = []
    /// The number of files that the last scan saved. The strip shows at least all of them.
    @Published var lastScanCount = 0
    /// The file that Quick Look shows now.
    @Published var quickLook: URL?
    /// The scanned photos that wait to go to Photos. The app keeps the list, so the photos wait also over a restart.
    @Published var waiting: [PhotoLibrary.PendingPhoto] = [] {
        didSet { defaults.set(try? JSONEncoder().encode(waiting), forKey: "waitingPhotos") }
    }
    /// Adds photos to Photos. The test copy of the app puts a step here that does not touch the library.
    var addToLibrary: ([PhotoLibrary.PendingPhoto], String) async throws -> [URL: String] = PhotoLibrary.add
    /// True while the waiting photos go to Photos.
    @Published var sending = false
    /// The prints that fly from the strip to the Photos button, just before they leave the strip.
    @Published var flying: Set<URL> = []
    /// The identifier of the photo in the Photos library for each file that the app added there.
    private var libraryIDs: [URL: String] = [:]
    /// True when the last job with the scanner ended in an error.
    @Published var lastFailed = false
    /// The file of each box that the app scanned. A scanned box is locked.
    @Published var scanned: [CropBox.ID: URL] = [:] { didSet { updateRestoredPreview() } }
    /// The boxes that the scanner reads now, and how far it got.
    /// The preview shows the correction of a box only while the box has a row. A change of the boxes in the scan changes that.
    @Published var scanning: ScanProgress? { didSet { if scanning?.ids != oldValue?.ids { updateRestoredPreview() } } }

    struct ScanProgress: Equatable {
        var ids: Set<CropBox.ID>
        /// The window that the scanner reads, in bed units.
        var area: BedRect
        /// The part of the window that the scanner read, from 0 to 1.
        var fraction: Double
    }

    @Published var host: String { didSet { defaults.set(host, forKey: "host") } }
    @Published var dpi: Int { didSet { defaults.set(dpi, forKey: "dpi") } }
    @Published var previewDpi: Int { didSet { defaults.set(previewDpi, forKey: "previewDpi") } }
    /// The scans are always in colour. The correction of faded colours makes black and white photos grey.
    let mode = ColorMode.color
    /// The files are always JPEG files. The Photos library and the edits of Photos use JPEG.
    let format = FileFormat.jpeg
    @Published var folder: URL { didSet { defaults.set(folder.path, forKey: "folder") } }
    @Published var destination: Destination {
        didSet {
            defaults.set(destination.rawValue, forKey: "destination")
            // Ask for the permission now, so that the question does not come in the middle of a scan.
            if destination.addsToPhotos { loadAlbums() }
            updateRestoredPreview()
        }
    }
    /// The name of the album in the Photos library that gets the photos. Empty means no album.
    /// The first start selects the album "Skanneri". The row offers to make it when the library does not have it.
    @Published var album: String { didSet { defaults.set(album, forKey: "album") } }
    /// The albums of the system Photos library. Nil until the app has the permission to read the library.
    @Published var albums: [String]?
    @Published var cropMargin: Double {
        didSet {
            defaults.set(cropMargin, forKey: "cropMargin")
            applyCropMargin()
        }
    }
    @Published var turns: QuarterTurns { didSet { defaults.set(turns.count, forKey: "turns") } }
    /// True when the app does the automatic steps: it finds the photos after a preview and chooses the correction of each photo.
    /// When it is false, the user does these steps. The buttons and the photo rows still offer them.
    @Published var auto: Bool {
        didSet {
            defaults.set(auto, forKey: "auto")
            updateRestoredPreview()
        }
    }
    /// The scanned box in the preview whose caption the user edits now.
    @Published var editingCaption: CropBox.ID?
    /// The text in the open caption field, in the preview or under a print.
    @Published var captionDraft = ""
    /// The writes of captions in files, one after the other. Photos must get a file only after its caption is written.
    private var captionWork: Task<Void, Never>?
    /// The saved photo whose caption the user edits now. The print of the photo shows a field for it.
    @Published var captionFile: URL?
    /// The caption of each saved file of this session, so the field does not need to read the file again.
    private var fileCaptions: [URL: String] = [:]
    /// The correction that the user chose in a photo row. A box without a choice gets the found correction.
    @Published var restoreChoices: [CropBox.ID: FadeRestore.Kind] = [:] { didSet { updateRestoredPreview() } }
    /// The correction found in the preview for each box, with the box as it was then.
    /// A box that moves gets a new measurement. The views read this, so it does not publish changes.
    private var foundKinds: [CropBox.ID: (box: CropBox, kind: FadeRestore.Kind)] = [:]

    /// True when the photo rows show the choice of the correction. The choice is always there.
    /// "Ei korjausta" in a row turns the correction off for that photo.
    let showsRestore = true

    /// The resolution of the preview. The preview shows the whole bed, so the resolution comes from its width.
    private func previewDpi(_ preview: CGImage) -> Int {
        Int((Double(preview.width) * Double(Bed.unitsPerInch) / Double(BedRect.full.width)).rounded())
    }

    /// Draws the correction of each box into a copy of the shown preview.
    /// The preview is small, so this is fast enough to follow a box that the user drags.
    private func updateRestoredPreview() {
        guard showsRestore, let preview, let shown = shownPreview, !boxes.isEmpty,
              var pixels = FadeRestore.Pixels(shown, width: shown.width, height: shown.height)
        else {
            restoredPreview = nil
            return
        }
        let source = ScanResult(image: preview, area: .full, dpi: previewDpi(preview))
        let unitsPerPixel = Double(BedRect.full.width) / Double(shown.width)
        // Each pixel gets the correction of the box on top only. The selected box is on top, then the later boxes.
        // The loop goes from the top box down and marks each pixel that a box took.
        var taken = [Bool](repeating: false, count: pixels.width * pixels.height)
        for box in stackOrder.reversed() {
            // After the scan, a photo has no row, and the preview shows it as the scanner read it.
            let kind = hasRow(box) ? restoreKind(for: box) : .off
            // A box without a correction still covers the boxes under it.
            let correction = kind == .off ? nil : Output.crop(source, to: box).flatMap { FadeRestore.correction(kind, for: $0) }
            // The corners in pixels of the preview. The box is convex, so a point is inside when it is on the same side of all four sides.
            let corners = box.corners.map { CGPoint(x: $0.x / unitsPerPixel, y: $0.y / unitsPerPixel) }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            let x0 = max(Int(xs.min()!), 0), x1 = min(Int(xs.max()!.rounded(.up)), pixels.width - 1)
            let y0 = max(Int(ys.min()!), 0), y1 = min(Int(ys.max()!.rounded(.up)), pixels.height - 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            let width = pixels.width
            taken.withUnsafeMutableBufferPointer { taken in
            pixels.bytes.withUnsafeMutableBufferPointer { p in
                for y in y0...y1 {
                    for x in x0...x1 {
                        let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                        var positive = 0, negative = 0
                        for k in 0..<4 {
                            let a = corners[k], b = corners[(k + 1) % 4]
                            let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
                            if cross > 0 { positive += 1 } else if cross < 0 { negative += 1 }
                        }
                        let index = y * width + x
                        if (positive == 0 || negative == 0) && !taken[index] {
                            taken[index] = true
                            if let correction { FadeRestore.apply(correction, to: p, at: index * 4) }
                        }
                    }
                }
            }
            }
        }
        restoredPreview = pixels.image()
    }

    /// The correction for the box: the choice of the user, or the correction found in the preview.
    /// Without the automatic steps, a box without a choice gets no correction.
    func restoreKind(for box: CropBox) -> FadeRestore.Kind {
        if let choice = restoreChoices[box.id] { return choice }
        if !auto { return .off }
        if let found = foundKinds[box.id], found.box == box { return found.kind }
        var kind = FadeRestore.Kind.color
        if let preview {
            if let part = Output.crop(ScanResult(image: preview, area: .full, dpi: previewDpi(preview)), to: box) {
                kind = FadeRestore.kind(of: part)
            }
        }
        foundKinds[box.id] = (box, kind)
        return kind
    }

    private let defaults = UserDefaults.standard
    private var browser: NWBrowser?
    private var job: Task<Void, Never>?

    init() {
        host = defaults.string(forKey: "host") ?? ""
        dpi = defaults.object(forKey: "dpi") as? Int ?? 600
        previewDpi = defaults.object(forKey: "previewDpi") as? Int ?? 75
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        // The default folder has the name of the app.
        folder = URL(fileURLWithPath: defaults.string(forKey: "folder") ?? desktop.appendingPathComponent("Skanneri").path)
        destination = Destination(rawValue: defaults.string(forKey: "destination") ?? "") ?? .folder
        album = defaults.string(forKey: "album") ?? "Skanneri"
        cropMargin = CropMargin.nearest(defaults.object(forKey: "cropMargin") as? Double ?? CropMargin.paperEdge)
        turns = QuarterTurns(defaults.integer(forKey: "turns"))
        auto = defaults.object(forKey: "auto") as? Bool ?? true
        startBrowsing()
        // The photos that did not go to Photos before the app closed wait on the strip again.
        let stored = defaults.data(forKey: "waitingPhotos")
            .flatMap { try? JSONDecoder().decode([PhotoLibrary.PendingPhoto].self, from: $0) } ?? []
        waiting = stored.filter { FileManager.default.fileExists(atPath: $0.original.path) }
        PhotoLibrary.cleanCache(keeping: Set(waiting.map(\.original.standardizedFileURL)))
        if !waiting.isEmpty {
            addRecent(waiting.map(\.shown), editFiles: Dictionary(waiting.compactMap { photo in
                photo.edit.map { (photo.shown, $0) } }) { first, _ in first })
        }
    }

    /// Reads the album names of the system library again. The user can choose another system library while the app runs.
    func loadAlbums() {
        Task {
            albums = await PhotoLibrary.requestAccess(readWrite: true) ? PhotoLibrary.albumTitles() : nil
        }
    }

    /// Makes the album in the system library and selects it.
    func createAlbum(named title: String) {
        let title = title.trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty else { return }
        Task {
            do {
                try await PhotoLibrary.createAlbum(named: title)
                album = title
                loadAlbums()
            } catch {
                status = error.localizedDescription
                statusStep = .scan
            }
        }
    }

    /// The folder that gets the files. When only the Photos library keeps the photos, the files go to a cache folder.
    var saveFolder: URL {
        destination.keepsFiles ? folder : PhotoLibrary.cacheFolder
    }

    /// Adds saved files to the front of the recent list one at a time, so each print drops in on its own.
    /// The small images are made away from the main thread.
    /// A file with an edit in Photos shows the edited image.
    func addRecent(_ files: [URL], edits: [URL: CGImage] = [:], editFiles: [URL: URL] = [:]) {
        lastScanCount = files.count
        Task {
            for file in files {
                let edited = edits[file]
                let editFile = editFiles[file]
                let scan = await Task.detached(priority: .utility) {
                    RecentScan(url: file, edited: edited, editFile: editFile)
                }.value
                withAnimation(.spring(duration: 0.45, bounce: 0.25)) {
                    recent.insert(scan, at: 0)
                }
                try? await Task.sleep(for: .milliseconds(220))
            }
        }
    }

    /// Opens a saved photo. A photo in the Photos library opens in Photos. Other photos open in Quick Look.
    /// A photo in the Photos library does not open in Quick Look, also when Photos cannot show it.
    /// When Photos cannot show the photo, a message tells why.
    func open(_ file: URL) {
        guard let id = libraryIDs[file] else {
            quickLook = file
            return
        }
        Task {
            guard let problem = await PhotoLibrary.show(id) else { return }
            showOpenProblem(problem, file: file)
        }
    }

    /// Tells the user why Photos does not show the photo.
    private func showOpenProblem(_ problem: PhotoLibrary.ShowProblem, file: URL) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        switch problem {
        case .deleted:
            alert.messageText = "Kuva \(file.lastPathComponent) on poistettu Kuvista"
            alert.informativeText = "Järjestelmän kuvakirjastossa ei ole enää tätä kuvaa."
        case .otherLibraryOpen:
            alert.messageText = "Kuvissa on auki toinen kirjasto"
            alert.informativeText = "Kuva \(file.lastPathComponent) on järjestelmän kuvakirjastossa. "
                + "Avaa se pitämällä Optio-näppäintä painettuna, kun käynnistät Kuvat."
        case .noControl(let message):
            alert.messageText = "Kuvat-sovellus ei avannut kuvaa"
            alert.informativeText = message.isEmpty ? "AppleScript-komento epäonnistui." : message
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    /// The caption of a saved photo.
    func caption(of file: URL) -> String {
        if let caption = fileCaptions[file] { return caption }
        let caption = Output.caption(of: file)
        fileCaptions[file] = caption
        return caption
    }

    /// Gives a saved photo a new caption, in its file and in Photos.
    /// The caption goes in the file also when only Photos keeps the photo, so Quick Look and the field show it.
    func setCaption(_ caption: String, of file: URL) {
        let caption = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard caption != self.caption(of: file) else { return }
        fileCaptions[file] = caption
        // The copy of the original that waits to go to Photos needs the caption too.
        let files = [file] + waiting.filter { $0.shown == file && $0.original != file }.map(\.original)
        let previous = captionWork
        captionWork = Task {
            await previous?.value
            do {
                try await Task.detached(priority: .userInitiated) {
                    for file in files { try Output.setCaption(caption, of: file) }
                }.value
            } catch {
                showProblem("Kuvatekstiä ei tallennettu kuvaan \(file.lastPathComponent)", error.localizedDescription)
            }
        }
    }

    /// True when the user can still change the caption of a saved photo.
    /// A photo in Photos keeps its caption, because Photos read the caption when it got the photo.
    func canEditCaption(_ file: URL) -> Bool {
        !isInLibrary(file)
    }

    /// Opens the caption field on a scanned photo in the preview. An open field saves its text first.
    func editCaption(of box: CropBox.ID) {
        commitCaption()
        guard let file = scanned[box], canEditCaption(file) else { return }
        captionDraft = caption(of: file)
        editingCaption = box
    }

    /// Opens the caption field under the print of a saved photo. An open field saves its text first.
    func editCaption(of file: URL) {
        commitCaption()
        guard canEditCaption(file) else { return }
        captionDraft = caption(of: file)
        captionFile = file
    }

    /// Saves the text of the open caption field and closes the field.
    func commitCaption() {
        if let box = editingCaption, let file = scanned[box] { setCaption(captionDraft, of: file) }
        if let file = captionFile { setCaption(captionDraft, of: file) }
        editingCaption = nil
        captionFile = nil
    }

    /// The scanned box after this one in reading order, for the caption field. The last box gives nil.
    func scannedBox(after id: CropBox.ID) -> CropBox.ID? {
        guard let index = boxes.firstIndex(where: { $0.id == id }) else { return nil }
        return boxes[(index + 1)...].first { scanned[$0.id] != nil }?.id
    }

    /// Sends the waiting photos to Photos, with their captions and corrections.
    /// The prints of the photos then leave the strip.
    /// The Photos button sends the photos, and so do a new preview and the end of the app.
    func sendToPhotos() {
        Task { await sendWaiting(showProblems: true) }
    }

    /// Sends the waiting photos and returns when Photos has them, or when the sending failed.
    /// The photos that do not go to Photos keep waiting.
    func sendWaiting(showProblems: Bool) async {
        // Photos reads the caption from the file, so the open caption field saves its text first.
        commitCaption()
        while sending { try? await Task.sleep(for: .milliseconds(50)) }
        await captionWork?.value
        guard !waiting.isEmpty else { return }
        let photos = waiting
        let album = album
        sending = true
        do {
            let ids = try await addToLibrary(photos, album)
            libraryIDs.merge(ids) { _, new in new }
            // The prints fly into the button first. Then they leave the strip, and the badge goes.
            let sent = Set(photos.map(\.shown))
            withAnimation(.easeIn(duration: 0.5)) { flying = sent }
            try? await Task.sleep(for: .milliseconds(520))
            recent.removeAll { sent.contains($0.url) }
            flying = []
            waiting.removeAll { photos.contains($0) }
            // Photos keeps its own copies, so the files that only waited for Photos go.
            for photo in photos {
                if let edit = photo.edit { try? FileManager.default.removeItem(at: edit) }
                if photo.original != photo.shown { try? FileManager.default.removeItem(at: photo.original) }
            }
        } catch {
            if showProblems { showProblem("Kuvia ei siirretty Kuviin", error.localizedDescription) }
        }
        sending = false
    }

    /// Shows a problem in a sheet on the window.
    private func showProblem(_ title: String, _ text: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window, completionHandler: nil)
        } else {
            alert.runModal()
        }
    }

    /// True when the app added the file to the Photos library in this session.
    func isInLibrary(_ file: URL) -> Bool {
        libraryIDs[file] != nil
    }

    /// True when the file stays in the chosen folder, and not only in the cache folder.
    func isKeptFile(_ file: URL) -> Bool {
        file.deletingLastPathComponent().standardizedFileURL != PhotoLibrary.cacheFolder.standardizedFileURL
    }

    var selectedIndex: Int? {
        boxes.firstIndex { $0.id == selection }
    }

    /// The boxes that wait for a scan.
    var pendingBoxes: [CropBox] {
        boxes.filter { scanned[$0.id] == nil }
    }

    /// True when the box has a row in the side bar: it waits for a scan, or the scanner reads it now.
    func hasRow(_ box: CropBox) -> Bool {
        scanned[box.id] == nil || scanning?.ids.contains(box.id) == true
    }

    /// True when each box has its file. Then only a new preview starts again.
    var allScanned: Bool {
        !boxes.isEmpty && pendingBoxes.isEmpty
    }

    /// Detection replaces the boxes and clears the scan marks, so it also starts a scanned page again.
    var canDetect: Bool {
        preview != nil && !busy
    }

    /// The user cannot change a box while a scan runs, or after the app scanned it.
    func isLocked(_ box: CropBox) -> Bool {
        busy || scanned[box.id] != nil
    }

    /// The typed host wins. Without one, the app uses the first scanner that Bonjour found.
    var endpoint: NWEndpoint? {
        let typed = host.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty {
            return .hostPort(host: NWEndpoint.Host(typed), port: 9400)
        }
        guard let name = discovered.first else { return nil }
        return .service(name: name, type: "_scanner._tcp", domain: "local.", interface: nil)
    }

    private func startBrowsing() {
        let browser = NWBrowser(for: .bonjour(type: "_scanner._tcp", domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            }.sorted()
            Task { @MainActor in self?.discovered = names }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func testConnection() {
        run(.connection, "Yhdistetään…") { client in
            let name = try await client.modelName()
            self.status = name.isEmpty ? "Yhteys toimii." : "Yhteys toimii: \(name)."
        }
    }

    /// The file of the last preview. A check of the detection can use the preview that the user saw.
    static var lastPreviewFile: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("local.skanneri/last-preview.jpg")
    }

    /// Writes the preview to `lastPreviewFile` in the background. A failure changes nothing for the user.
    private static func keepLastPreview(_ image: CGImage, dpi: Int) {
        let file = lastPreviewFile
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Output.write(image, dpi: dpi, format: .jpeg, to: file)
        }
    }

    func scanPreview() {
        // The new preview ends the page. The photos of the page go to Photos with the captions that the user wrote.
        if !busy && !waiting.isEmpty { sendToPhotos() }
        let request = ScanRequest(dpi: previewDpi, mode: .color, area: .full)
        run(.preview, "Esikatsellaan…") { client in
            // The last page and its boxes go away at once. The new preview then grows as the scanner reads it.
            self.preview = nil
            self.boxes = []
            self.scanned = [:]
            self.selection = nil
            let growing = Growing()
            let result = try await client.scan(request, progress: { lines, total in
                Task { @MainActor in self.progress = total > 0 ? min(1, Double(lines) / Double(total)) : nil }
            }, partial: { image in
                Task { @MainActor in if growing.open { self.preview = image } }
            })
            // A late part must not cover the whole image.
            growing.open = false
            self.preview = result.image
            Self.keepLastPreview(result.image, dpi: request.dpi)
            await self.settle()
            self.clearBoxes()
            self.clearUndo()
            // The detection takes almost no time, so it runs after each preview when the automatic steps are on.
            if self.auto {
                self.findBoxes()
            } else {
                self.status = ""
            }
        }
    }

    /// The progress to draw at a given time.
    func shownProgress(at date: Date) -> Double {
        smoother.value(at: date)
    }

    /// Lets the parts of a preview show until the whole image is there.
    @MainActor private final class Growing {
        var open = true
    }

    func detect() {
        guard canDetect else { return }
        undoable("Tunnista kuvat") { findBoxes() }
    }

    /// Finds the photos in the preview. A new preview calls this while its job still counts as busy,
    /// so this skips the checks that `detect` makes.
    private func findBoxes() {
        guard let preview else { return }
        statusStep = .preview
        do {
            scanned = [:]
            boxes = try AutoCrop.detect(in: preview, margin: cropMargin)
            sortBoxes()
            selection = nil
            // The photo list shows what detection found. Only an empty result needs a word.
            status = boxes.isEmpty ? "Kuvia ei löytynyt. Vedä rajaus hiirellä." : ""
        } catch {
            status = "Tunnistus epäonnistui: \(error.localizedDescription)"
        }
    }

    /// Finds the photo at a point of the bed, for a double click on an empty part of the preview.
    /// It finds photos that the detection missed, for example a dark photo on a dark page.
    func findPhoto(at point: CGPoint) {
        guard !busy, let preview else { return }
        do {
            guard let box = try AutoCrop.detect(at: point, in: preview, margin: cropMargin, avoiding: boxes) else {
                status = "Kohdasta ei löytynyt kuvaa. Vedä rajaus hiirellä."
                return
            }
            undoable("Tunnista kuva") {
                boxes.append(box)
                sortBoxes()
                selection = box.id
            }
            status = ""
        } catch {
            status = "Tunnistus epäonnistui: \(error.localizedDescription)"
        }
    }

    /// Fits a box that the user placed roughly onto the photo under it, for a double click in the box.
    func refit(_ id: CropBox.ID, at point: CGPoint) {
        guard !busy, let preview, let index = boxes.firstIndex(where: { $0.id == id }) else { return }
        do {
            let others = boxes.filter { $0.id != id }
            guard let box = try AutoCrop.refit(boxes[index], at: point, in: preview, margin: cropMargin, avoiding: others) else {
                status = "Kuvan reunoja ei löytynyt. Säädä rajaus hiirellä."
                return
            }
            undoable("Sovita rajaus") { boxes[index] = box }
            status = ""
        } catch {
            status = "Tunnistus epäonnistui: \(error.localizedDescription)"
        }
    }

    /// Scans all boxes that have no file yet in one pass, then cuts each photo from that scan.
    /// One pass is faster than a pass for each box, because each pass has its own start and return.
    /// The scan needs at least one box. To scan the whole bed, draw a box over it.
    func scan() {
        guard !busy, preview != nil else { return }
        let targets = pendingBoxes
        guard !targets.isEmpty else { return }
        let dpi = dpi
        let mode = mode
        let turns = turns
        let destination = destination
        let folder = saveFolder
        let album = album
        // The correction of each photo as its row shows it now.
        let kinds = showsRestore ? Dictionary(uniqueKeysWithValues: targets.map { ($0.id, restoreKind(for: $0)) }) : [:]
        let label = targets.count > 1 ? "Skannataan \(targets.count) kuvaa…" : "Skannataan…"
        run(.scan, label) { client in
            // Check the permission and the album before the scan, so that a problem does not waste a scan.
            if destination.addsToPhotos { try await PhotoLibrary.check(album: album) }
            // The scanner paints a white frame on the edges of the window, so the window has a margin.
            let area = targets.dropFirst().reduce(targets[0].bounds) { $0.union($1.bounds) }
                .expanded(by: BedRect.edgeMargin)
            self.scanning = ScanProgress(ids: Set(targets.map(\.id)), area: area, fraction: 0)
            let result = try await client.scan(ScanRequest(dpi: dpi, mode: mode, area: area)) { lines, total in
                let part = total > 0 ? min(1, Double(lines) / Double(total)) : 0
                Task { @MainActor in
                    self.progress = part
                    self.scanning?.fraction = part
                }
            }
            await self.settle()
            var images: [URL: (CGImage, FadeRestore.Kind)] = [:]
            for box in targets {
                guard let cropped = Output.crop(result, to: box), let image = turns.rotate(cropped) else {
                    throw ScannerError.badImage
                }
                let url = try Output.save(image, dpi: dpi, format: self.format, folder: folder)
                self.fileCaptions[url] = ""
                self.scanned[box.id] = url
                if let kind = kinds[box.id], kind != .off { images[url] = (image, kind) }
            }
            // The levels come from the scan, which is sharper than the preview.
            let edits = await Task.detached(priority: .userInitiated) {
                var edits: [URL: CGImage] = [:]
                for (file, (image, kind)) in images {
                    if let restored = FadeRestore.restore(image, as: kind) { edits[file] = restored }
                }
                return edits
            }.value
            if destination.addsToPhotos {
                // The photos wait on the strip until the user sends them to Photos, so the user can first write the captions.
                // Photos gets the original and the correction as an edit, so the user can revert the correction there.
                // The correction waits in a file of its own. When the folder keeps the corrected photo,
                // Photos gets a copy of the original.
                let files = targets.compactMap { self.scanned[$0.id] }
                let keepsFiles = destination.keepsFiles
                let pending = try await Task.detached(priority: .userInitiated) {
                    let folder = PhotoLibrary.waitingFolder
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
                self.waiting.append(contentsOf: pending)
            }
            if destination.keepsFiles {
                // The folder gets the corrected photo. The original for Photos is already copied.
                let format = self.format
                try await Task.detached(priority: .userInitiated) {
                    for (file, image) in edits {
                        try Output.write(image, dpi: dpi, format: format, to: file)
                    }
                }.value
            }
            // The effect ends after the files are saved, so the frames of the boxes do not come back for a moment.
            // The shade, the shadow and the scan line fade out softly. The photos stay as they are.
            withAnimation(.easeInOut(duration: 0.8)) { self.scanning = nil }
            // The green boxes and file names show the result, so the status stays empty.
            self.status = ""
            self.clearUndo()
            self.addRecent(targets.compactMap { self.scanned[$0.id] }, edits: edits)
        }
    }

    /// Fits each detected box again after the crop margin changes. A scanned box keeps its crop.
    private func applyCropMargin() {
        for index in boxes.indices where scanned[boxes[index].id] == nil {
            boxes[index] = boxes[index].fitted(cropMargin)
        }
    }

    /// Turns the view, and the saved files, clockwise by a number of quarter turns.
    func rotate(by quarterTurns: Int) {
        turns = QuarterTurns(turns.count + quarterTurns)
        sortBoxes()
    }

    /// Numbers the boxes in reading order, as the user sees them.
    /// Two boxes are in the same row if their centers are less than half a box height apart.
    private func sortBoxes() {
        let turns = turns
        func height(_ box: CropBox) -> Double {
            turns.swapsAxes ? box.size.width : box.size.height
        }
        boxes.sort { a, b in
            let pa = turns.toDisplay(a.center)
            let pb = turns.toDisplay(b.center)
            if abs(pa.y - pb.y) < min(height(a), height(b)) / 2 {
                return pa.x < pb.x
            }
            return pa.y < pb.y
        }
    }

    func cancel() {
        job?.cancel()
    }

    /// Turns the selected box by a number of degrees. Gives false when no box can turn.
    @discardableResult
    func turnSelected(by degrees: Double) -> Bool {
        guard let index = selectedIndex, !isLocked(boxes[index]) else { return false }
        let angle = ((boxes[index].angle + degrees) * 10).rounded() / 10
        undoable("Käännä rajaus") {
            boxes[index].angle = min(max(angle, -PreviewCanvas.maxAngle), PreviewCanvas.maxAngle)
            boxes[index].edges = nil
        }
        return true
    }

    func deleteSelected() {
        guard let index = selectedIndex, !isLocked(boxes[index]) else { return }
        undoable("Poista rajaus") {
            boxes.remove(at: index)
            selection = nil
        }
    }

    /// The shown read line trails the scanner a little. At the end of a scan it catches up softly before the job ends.
    private func settle() async {
        smoother.finish()
        for _ in 0..<60 where smoother.value(at: Date()) < 0.995 {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    /// Removes all boxes and their scan marks.
    func clearBoxes() {
        guard !busy else { return }
        // A new preview calls this too, so it must clear the scan marks.
        boxes = []
        scanned = [:]
        restoreChoices = [:]
        commitCaption()
        foundKinds = [:]
        selection = nil
    }

    private func run(_ step: Step, _ message: String, _ work: @escaping @MainActor (ScannerClient) async throws -> Void) {
        guard !busy else { return }
        statusStep = step
        guard let endpoint else {
            status = "Skanneria ei löytynyt. Kirjoita sen osoite asetuksiin."
            return
        }
        busy = true
        running = step
        progress = nil
        status = message
        job = Task {
            do {
                try await work(ScannerClient(endpoint: endpoint))
                lastFailed = false
            } catch is CancellationError {
                status = "Peruttu."
            } catch {
                status = error.localizedDescription
                lastFailed = true
            }
            busy = false
            running = nil
            progress = nil
            scanning = nil
        }
    }
}

/// Follows a value that moves in steps, with a smooth speed.
/// The shown value has a speed that changes gradually, so it starts and stops softly.
/// It aims to reach each step at about the time the next step comes, and it never passes the last step.
@MainActor
final class ProgressSmoother {
    private var target = 0.0
    private var shown = 0.0
    private var speed = 0.0
    private var lastDate: Date?
    private var lastStep: Date?
    /// The time between two steps. The scanner sends its blocks at a steady pace.
    private var interval = 0.5
    /// How fast the speed follows its goal, in seconds. A bigger value gives a softer start.
    private let easing = 0.4

    func set(_ step: Double, at now: Date = Date()) {
        if step < target {
            // A new job starts from the beginning.
            reset()
        }
        _ = value(at: now)
        target = step
        if let lastStep {
            // Smooth the time between steps, because one late block must not change the speed much.
            interval = interval * 0.6 + min(max(now.timeIntervalSince(lastStep), 0.05), 3) * 0.4
        }
        lastStep = now
    }

    /// The scanner has sent the last block. The shown value then moves to the end in a short time.
    func finish() {
        _ = value(at: Date())
        target = 1
        interval = 0.15
    }

    func reset() {
        target = 0
        shown = 0
        speed = 0
        lastDate = nil
        lastStep = nil
        interval = 0.5
    }

    /// The value to show at a time. Several views ask for the same frame, so the same time gives the same value.
    func value(at date: Date) -> Double {
        guard let lastDate else {
            self.lastDate = date
            return shown
        }
        var time = date.timeIntervalSince(lastDate)
        guard time > 0 else { return shown }
        self.lastDate = date
        while time > 0 {
            let dt = min(time, 1.0 / 120)
            time -= dt
            // The goal speed reaches the step in a little more than one interval.
            let goal = max(0, target - shown) / (interval * 1.5)
            // The speed rises softly. It falls with the goal, so the value slows down before a step and never overshoots.
            speed = goal < speed ? goal : speed + (goal - speed) * min(1, dt / easing)
            shown = min(target, shown + speed * dt)
        }
        return shown
    }
}

/// The scanner paints a white frame of about 2 mm along each edge of an image.
enum ScannerFrame {
    /// The image with the frame cut away. The frame pixels become clear, so the canvas background shows there.
    /// A side counts as frame while its whole row is almost pure white, up to 3 mm in.
    /// In a preview in progress, the lower edge is the scan line, so it has no frame.
    static func hidden(in image: CGImage) -> CGImage? {
        let width = image.width
        let height = image.height
        guard width > 20, height > 20 else { return nil }
        let rowBytes = width * 4
        var pixels = [UInt8](repeating: 0, count: rowBytes * height)
        let made = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: rowBytes, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            let bytes = buffer.bindMemory(to: UInt8.self)
            // The pixels per millimetre follow from the width of the bed.
            let limit = Int(Double(width) / (Double(Bed.width) / Double(Bed.unitsPerInch) * 25.4) * 3)
            func white(_ indices: [Int]) -> Bool {
                var sum = 0
                for index in indices {
                    // A part that the scanner has not read yet is clear, and it is not frame.
                    guard bytes[index + 3] == 255 else { return false }
                    sum += Int(bytes[index]) + Int(bytes[index + 1]) + Int(bytes[index + 2])
                }
                return sum >= indices.count * 3 * 250
            }
            // A preview in progress is clear below the rows that the scanner has read.
            // The side columns then count only the rows read so far.
            let read = (0..<height).first { bytes[$0 * rowBytes + 3] != 255 } ?? height
            guard read > 20 else { return image }
            func row(_ y: Int) -> [Int] { (0..<width).map { y * rowBytes + $0 * 4 } }
            func column(_ x: Int) -> [Int] { (0..<read).map { $0 * rowBytes + x * 4 } }
            func depth(_ line: (Int) -> [Int]) -> Int {
                var count = 0
                while count < limit, white(line(count)) { count += 1 }
                return count
            }
            func clear(_ indices: [Int]) {
                for index in indices {
                    for channel in 0..<4 { bytes[index + channel] = 0 }
                }
            }
            let top = depth(row)
            let bottom = read == height ? depth { row(height - 1 - $0) } : 0
            let left = depth(column)
            let right = depth { column(width - 1 - $0) }
            guard top + bottom + left + right > 0 else { return image }
            for y in 0..<top { clear(row(y)) }
            for y in 0..<bottom { clear(row(height - 1 - y)) }
            for x in 0..<left { clear(column(x)) }
            for x in 0..<right { clear(column(width - 1 - x)) }
            return context.makeImage()
        }
        return made
    }
}
