import AppKit
import CoreGraphics
import Foundation
import Network
import Observation
import SwiftUI

/// The state of the app: the settings, the preview, the crop boxes and the running job.
@MainActor
@Observable
final class ScanModel {
    var preview: CGImage? {
        didSet {
            shownPreview = preview.flatMap(ScannerFrame.hidden) ?? preview
        }
    }
    /// The preview as the canvas shows it, without the white frame that the scanner paints on its edges.
    /// The detection uses `preview`, which keeps the frame.
    private(set) var shownPreview: CGImage?
    /// The image file that the preview came from. It is nil for a preview from the scanner.
    /// The left and right arrow keys open the image before or after this file in its folder.
    var previewFile: URL?
    /// The name of `previewFile` and its place in the folder, for example "page8-150dpi.jpg (3/12)".
    /// The bottom of the side bar shows it.
    var previewFileLabel: String?
    /// Reads the arrow keys that go through the images of the folder. `showPage` starts it.
    @ObservationIgnored var folderKeyMonitor: Any?
    /// The boxes, the selection, the scan marks and the chosen corrections of the page in the preview.
    var page = Page()
    var boxes: [CropBox] {
        get { page.boxes }
        set { page.boxes = newValue }
    }
    var selection: CropBox.ID? {
        get { page.selection }
        set { page.selection = newValue }
    }
    /// The box under the pointer, in the preview or in the photo list. Both show it with a highlight.
    /// The hovered box lies on top for as long as the pointer is over it or its row.
    var hovered: CropBox.ID?

    /// The boxes from the bottom to the top. A later box lies on an earlier box.
    /// The hovered box lies on top of these, and the selected box on top of all.
    var stackOrder: [CropBox] {
        page.stackOrder(hovered: hovered, busy: busy)
    }
    /// The undo manager of the window. The window sets it when it opens.
    @ObservationIgnored weak var undoManager: UndoManager?
    var status = ""
    /// The step that the status text belongs to. The side bar shows the text in that step.
    var statusStep: Step?
    /// The step that the scanner works on now.
    var running: Step?
    var settingsOpen = false

    enum Step {
        case connection, preview, scan
    }
    var progress: Double? {
        didSet {
            if let progress { smoother.set(progress) } else { smoother.reset() }
        }
    }
    /// The scanner sends its image in blocks, so `progress` moves in steps.
    /// The views draw the read line from this smoother, which moves at an even speed between the steps.
    let smoother = ProgressSmoother()
    var busy = false
    var discovered: [String] = []
    /// The files that this session saved, newest first, with small images for the side bar.
    var recent: [RecentScan] = []
    /// The number of files that the last scan saved. The strip shows at least all of them.
    var lastScanCount = 0
    var quickLook: URL?
    /// The scanned photos on their way to Photos: the waiting photos, their captions and the photos that Photos has.
    let handoff = PhotoHandoff()
    /// The prints that fly from the strip to the Photos button, just before they leave the strip.
    var flying: Set<URL> = []
    /// True when the last job with the scanner ended in an error.
    var lastFailed = false
    var scanned: [CropBox.ID: URL] {
        get { page.scanned }
        set { page.scanned = newValue }
    }
    /// The boxes that the scanner reads now, and how far it got.
    /// The preview shows the correction of a box only while the box has a row. A change of the boxes in the scan changes that.
    var scanning: ScanProgress?

    struct ScanProgress: Equatable {
        var ids: Set<CropBox.ID>
        /// The window that the scanner reads, in bed units.
        var area: BedRect
        /// The part of the window that the scanner read, from 0 to 1.
        var fraction: Double

        /// The bed row that the scanner read to, when the shown progress is at `shown`.
        func readTo(_ shown: Double) -> Double {
            Double(area.y) + Double(area.height) * shown
        }
    }

    var host: String { didSet { defaults.set(host, forKey: "host") } }
    var dpi: Int { didSet { defaults.set(dpi, forKey: "dpi") } }
    var previewDpi: Int { didSet { defaults.set(previewDpi, forKey: "previewDpi") } }
    /// The scans are always in colour. The correction of faded colours makes black and white photos grey.
    let mode = ColorMode.color
    /// The files are always JPEG files. The Photos library and the edits of Photos use JPEG.
    let format = FileFormat.jpeg
    var folder: URL { didSet { defaults.set(folder.path, forKey: "folder") } }
    var destination: Destination {
        didSet {
            defaults.set(destination.rawValue, forKey: "destination")
            // Ask for the permission now, so that the question does not come in the middle of a scan.
            if destination.addsToPhotos { loadAlbums() }
        }
    }
    /// The name of the album in the Photos library that gets the photos. Empty means no album.
    /// The first start selects the album "Skanneri". The row offers to make it when the library does not have it.
    var album: String { didSet { defaults.set(album, forKey: "album") } }
    /// The albums of the system Photos library. Nil until the app has the permission to read the library.
    var albums: [String]?
    var cropMargin: Double {
        didSet {
            defaults.set(cropMargin, forKey: "cropMargin")
            applyCropMargin()
        }
    }
    var turns: QuarterTurns { didSet { defaults.set(turns.count, forKey: "turns") } }
    /// True when the app does the automatic steps: it finds the photos after a preview and chooses the correction of each photo.
    /// When it is false, the user does these steps. The buttons and the photo rows still offer them.
    var auto: Bool {
        didSet {
            defaults.set(auto, forKey: "auto")
        }
    }
    /// The scanned box in the preview whose caption the user edits now.
    var editingCaption: CropBox.ID?
    /// The text in the open caption field in the preview.
    var captionDraft = ""
    var restoreChoices: [CropBox.ID: FadeRestore.Kind] {
        get { page.restoreChoices }
        set { page.restoreChoices = newValue }
    }
    /// The corrected preview and the corrections found in the preview.
    /// The views read it, so the views do not observe it. Its input comes from observed values.
    @ObservationIgnored private var correction = PreviewCorrection()

    /// True when the photo rows show the choice of the correction. The choice is always there.
    /// "Ei korjausta" in a row turns the correction off for that photo.
    let showsRestore = true

    /// The shown preview with the correction of faded colours in each box, as the photo rows choose it.
    /// Nil when the correction is off or when there are no boxes.
    /// It follows the boxes, their stack, their corrections and the scan. The same input gives the same image again.
    var restoredPreview: CGImage? {
        guard showsRestore, let preview, let shown = shownPreview, !boxes.isEmpty else { return nil }
        // The selected box is on top, then the hovered box, then the later boxes.
        // After the scan, a photo has no row, and the preview shows it as the scanner read it.
        let layers = stackOrder.reversed().map { box in
            PreviewCorrection.Layer(box: box, kind: hasRow(box) ? restoreKind(for: box) : .off)
        }
        return correction.image(preview: preview, shown: shown, layers: layers)
    }

    /// The correction for the box: the choice of the user, or the correction found in the preview.
    /// Without the automatic steps, a box without a choice gets no correction.
    func restoreKind(for box: CropBox) -> FadeRestore.Kind {
        if let choice = restoreChoices[box.id] { return choice }
        if !auto { return .off }
        guard let preview else { return .color }
        return correction.foundKind(for: box, in: preview)
    }

    private let defaults = UserDefaults.standard
    /// The scanner that the test copy of the app uses in place of the real scanner. The app leaves it nil.
    @ObservationIgnored var simulatedScanner: (any Scanner)?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var job: Task<Void, Never>?

    init() {
        host = defaults.string(forKey: "host") ?? ""
        dpi = defaults.object(forKey: "dpi") as? Int ?? 600
        previewDpi = defaults.object(forKey: "previewDpi") as? Int ?? 75
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        folder = URL(fileURLWithPath: defaults.string(forKey: "folder") ?? desktop.appendingPathComponent("Skanneri").path)
        destination = Destination(rawValue: defaults.string(forKey: "destination") ?? "") ?? .folder
        album = defaults.string(forKey: "album") ?? "Skanneri"
        cropMargin = CropMargin.nearest(defaults.object(forKey: "cropMargin") as? Double ?? CropMargin.paperEdge)
        turns = QuarterTurns(defaults.integer(forKey: "turns"))
        auto = defaults.object(forKey: "auto") as? Bool ?? true
        startBrowsing()
        handoff.onProblem = { [weak self] title, text in self?.showProblem(title, text) }
        // The photos that did not go to Photos before the app closed wait on the strip again.
        let waiting = handoff.waiting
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
        guard let id = handoff.libraryID(of: file) else {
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

    /// Opens the caption field on a scanned photo in the preview. An open field saves its text first.
    func editCaption(of box: CropBox.ID) {
        commitCaption()
        guard let file = scanned[box], handoff.canEditCaption(file) else { return }
        captionDraft = handoff.caption(of: file)
        editingCaption = box
    }

    /// Saves the text of the open caption field and closes the field.
    func commitCaption() {
        if let box = editingCaption, let file = scanned[box] { handoff.setCaption(captionDraft, of: file) }
        editingCaption = nil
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
        do {
            try await handoff.send(album: album) { sent in
                // The prints fly into the button first. Then they leave the strip, and the badge goes.
                withAnimation(.easeIn(duration: 0.5)) { flying = sent }
                try? await Task.sleep(for: .milliseconds(520))
                recent.removeAll { sent.contains($0.url) }
                flying = []
            }
        } catch {
            if showProblems { showProblem("Kuvia ei siirretty Kuviin", error.localizedDescription) }
        }
    }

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

    /// True when a click on the print of the file can open the photo: in Photos, or as a file in the folder.
    func canOpen(_ file: URL) -> Bool {
        handoff.isInLibrary(file) || isKeptFile(file)
    }

    /// True when the file stays in the chosen folder, and not only in the cache folder.
    func isKeptFile(_ file: URL) -> Bool {
        file.deletingLastPathComponent().standardizedFileURL != PhotoLibrary.cacheFolder.standardizedFileURL
    }

    var selectedIndex: Int? { page.selectedIndex }

    var pendingBoxes: [CropBox] { page.pendingBoxes }

    /// True when the box has a row in the side bar: it waits for a scan, or the scanner reads it now.
    func hasRow(_ box: CropBox) -> Bool {
        page.hasRow(box, scanning: scanning?.ids ?? [])
    }

    /// The boxes of the page as the box editor sees them.
    var editPage: EditPage {
        EditPage(boxes: boxes, selection: selection, stack: stackOrder.map(\.id),
                 scanned: Set(scanned.keys),
                 captionable: Set(scanned.filter { handoff.canEditCaption($0.value) }.keys),
                 busy: busy, hasPreview: preview != nil)
    }

    /// Takes the boxes and the selection from the box editor. A part that did not change stays as it is.
    func apply(_ edit: EditPage) {
        page.apply(edit)
    }

    /// True when each box has its file. Then only a new preview starts again.
    var allScanned: Bool { page.allScanned }

    /// Detection replaces the boxes and clears the scan marks, so it also starts a scanned page again.
    var canDetect: Bool {
        preview != nil && !busy && !searching
    }

    /// The user cannot change a box while a scan runs, or after the app scanned it.
    func isLocked(_ box: CropBox) -> Bool {
        page.isLocked(box, busy: busy)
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
        run(.connection, "Yhdistetään…") { scanner in
            let name = try await scanner.modelName()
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
        let request = ScanRequest(dpi: previewDpi, mode: .color, area: .full)
        run(.preview, "Esikatsellaan…") { scanner in
            // The last page goes away at once. The new preview then grows as the scanner reads it.
            self.endPage()
            let growing = Growing()
            let result = try await scanner.scan(request, progress: { lines, total in
                Task { @MainActor in self.progress = total > 0 ? min(1, Double(lines) / Double(total)) : nil }
            }, partial: { image in
                Task { @MainActor in if growing.open { self.preview = image } }
            })
            // A late part must not cover the whole image.
            growing.open = false
            Self.keepLastPreview(result.image, dpi: request.dpi)
            self.showPage(result.image, file: nil)
            await self.settle()
            await self.detectPage()
        }
    }

    /// Ends the page in the preview. A new page calls this before it shows its image.
    /// The waiting photos of the page go to Photos with the captions that the user wrote.
    /// The boxes, the scan marks, the corrections and the undo steps of the page go away.
    func endPage() {
        // The caption needs the scan mark of its box, so the open caption field saves its text first.
        commitCaption()
        if !handoff.waiting.isEmpty { sendToPhotos() }
        preview = nil
        previewFile = nil
        previewFileLabel = nil
        page = Page()
        correction.forget()
        clearUndo()
    }

    /// Shows the image of a new page after `endPage`. The file is nil for a preview from the scanner.
    /// The arrow keys go through the folder of the file.
    func showPage(_ image: CGImage, file: URL?) {
        preview = image
        previewFile = file
        previewFileLabel = file.map { folderPosition(of: $0) }
        if file != nil { installFolderKeys() }
    }

    /// Finds the photos of a new page when the automatic steps are on.
    /// The detection of a new page records no undo step, because the page has no earlier state.
    /// The detection counts as a search, so a second detection or a double click waits.
    func detectPage() async {
        guard auto else {
            status = ""
            return
        }
        searching = true
        await findBoxes()
        searching = false
    }

    /// The progress to draw at a given time.
    func shownProgress(at date: Date) -> Double {
        smoother.value(at: date)
    }

    /// Lets the parts of a preview show until the whole image is there.
    @MainActor private final class Growing {
        var open = true
    }

    /// The detection runs off the main thread. It counts as a search, so a second detection or a double click waits.
    func detect() {
        guard canDetect else { return }
        let before = editState
        searching = true
        Task {
            await findBoxes()
            searching = false
            recordUndo(from: before, name: "Tunnista kuvat")
        }
    }

    /// Finds the photos in the preview. A new preview calls this while its job still counts as busy,
    /// so this skips the checks that `detect` makes.
    /// The result does not apply if the preview, the crop margin or the boxes changed during the detection.
    private func findBoxes() async {
        guard let preview else { return }
        statusStep = .preview
        let margin = cropMargin
        let start = boxes
        do {
            let found = try await AutoCrop.detect(in: preview, margin: margin)
            guard self.preview === preview, cropMargin == margin, boxes == start else { return }
            // The detection starts a scanned page again. The caption needs the scan mark of its box, so it saves first.
            commitCaption()
            page.replaceBoxes(with: found, turns: turns)
            // The photo list shows what detection found. Only an empty result needs a word.
            status = boxes.isEmpty ? "Kuvia ei löytynyt. Vedä rajaus hiirellä." : ""
        } catch {
            status = "Tunnistus epäonnistui: \(error.localizedDescription)"
        }
    }

    /// True while the search for one photo runs, after a double click. The search runs off the main thread,
    /// so the window stays open to the user. Another double click waits until the search ends.
    private(set) var searching = false

    /// Finds the photo at a point of the bed, for a double click on an empty part of the preview.
    /// It finds photos that the detection missed, for example a dark photo on a dark page.
    func findPhoto(at point: CGPoint) {
        guard !busy, !searching, let preview else { return }
        let margin = cropMargin
        let others = boxes
        search(in: preview) {
            try await AutoCrop.detect(at: point, in: preview, margin: margin, avoiding: others)
        } done: { [self] box in
            guard let box else {
                status = "Kohdasta ei löytynyt kuvaa. Vedä rajaus hiirellä."
                return
            }
            // A box that the user added during the search can cover the same photo.
            undoable("Tunnista kuva") { page.addFound(box, turns: turns) }
            status = ""
        }
    }

    /// Fits a box that the user placed roughly onto the photo under it, for a double click in the box.
    func refit(_ id: CropBox.ID, at point: CGPoint) {
        guard !busy, !searching, let preview, let rough = boxes.first(where: { $0.id == id }) else { return }
        let margin = cropMargin
        let others = boxes.filter { $0.id != id }
        search(in: preview) {
            try await AutoCrop.refit(rough, at: point, in: preview, margin: margin, avoiding: others)
        } done: { [self] box in
            guard let box else {
                status = "Kuvan reunoja ei löytynyt. Säädä rajaus hiirellä."
                return
            }
            // The user can move or remove the box during the search. Then the result does not apply.
            undoable("Sovita rajaus") { page.replace(rough, with: box) }
            status = ""
        }
    }

    /// Runs the search for one photo on a background thread and gives its result to `done` on the main thread.
    /// The result does not apply if the preview or the crop margin changed during the search.
    private func search(in preview: CGImage, _ work: @escaping @Sendable () async throws -> CropBox?,
                        done: @escaping @MainActor (CropBox?) -> Void) {
        let margin = cropMargin
        searching = true
        statusStep = .preview
        status = "Etsitään kuvaa…"
        Task {
            let result = await Task.detached(priority: .userInitiated) { () -> Result<CropBox?, Error> in
                do { return .success(try await work()) } catch { return .failure(error) }
            }.value
            searching = false
            if status == "Etsitään kuvaa…" { status = "" }
            guard self.preview === preview, cropMargin == margin, !busy else { return }
            switch result {
            case .success(let box): done(box)
            case .failure(let error): status = "Tunnistus epäonnistui: \(error.localizedDescription)"
            }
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
        let kinds = showsRestore ? Dictionary(uniqueKeysWithValues: targets.map { ($0.id, restoreKind(for: $0)) }) : [:]
        let label = targets.count > 1 ? "Skannataan \(targets.count) kuvaa…" : "Skannataan…"
        run(.scan, label) { scanner in
            // Check the permission and the album before the scan, so that a problem does not waste a scan.
            if destination.addsToPhotos { try await self.handoff.check(album: album) }
            guard let area = PageScan.window(for: targets) else { return }
            self.scanning = ScanProgress(ids: Set(targets.map(\.id)), area: area, fraction: 0)
            let result = try await scanner.scan(ScanRequest(dpi: dpi, mode: mode, area: area)) { lines, total in
                let part = total > 0 ? min(1, Double(lines) / Double(total)) : 0
                Task { @MainActor in
                    self.progress = part
                    self.scanning?.fraction = part
                }
            }
            await self.settle()
            let saved = try await PageScan.save(result, boxes: targets, turns: turns, kinds: kinds, format: self.format,
                                                folder: folder, destination: destination, handoff: self.handoff)
            self.scanned.merge(saved.files) { _, new in new }
            // The effect ends after the files are saved, so the frames of the boxes do not come back for a moment.
            // The shade, the shadow and the scan line fade out softly. The photos stay as they are.
            withAnimation(.easeInOut(duration: 0.8)) { self.scanning = nil }
            // The green boxes and file names show the result, so the status stays empty.
            self.status = ""
            self.clearUndo()
            self.addRecent(targets.compactMap { saved.files[$0.id] }, edits: saved.edits)
            let seams = await PageScan.checkSeams(result, boxes: targets, files: saved.files, log: ScanLog.url)
            let names = Array(Set(seams.flatMap(\.files))).sorted()
            if !names.isEmpty {
                self.status = "Mahdollinen häiriöviiva: \(names.joined(separator: ", ")). Tarkista kuva ja skannaa tarvittaessa uudelleen."
                self.statusStep = .scan
            }
        }
    }

    /// Fits each detected box again after the crop margin changes. A scanned box keeps its crop.
    private func applyCropMargin() {
        page.fit(margin: cropMargin)
    }

    /// Turns the view, and the saved files, clockwise by a number of quarter turns.
    func rotate(by quarterTurns: Int) {
        turns = QuarterTurns(turns.count + quarterTurns)
        page.sort(turns: turns)
    }

    func cancel() {
        job?.cancel()
    }

    /// Turns the selected box by a number of degrees. Gives false when no box can turn.
    @discardableResult
    func turnSelected(by degrees: Double) -> Bool {
        var turned = false
        undoable("Käännä rajaus") { turned = page.turnSelected(by: degrees, busy: busy) }
        return turned
    }

    func deleteSelected() {
        undoable("Poista rajaus") { page.deleteSelected(busy: busy) }
    }

    /// The shown read line trails the scanner a little. At the end of a scan it catches up softly before the job ends.
    private func settle() async {
        smoother.finish()
        for _ in 0..<60 where smoother.value(at: Date()) < 0.995 {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
    }

    /// Removes all boxes of the page, with their scan marks and corrections. The preview stays.
    func clearBoxes() {
        guard !busy else { return }
        // The caption needs the scan mark of its box, so the open caption field saves its text first.
        commitCaption()
        page = Page()
        correction.forget()
    }

    private func run(_ step: Step, _ message: String, _ work: @escaping @MainActor (any Scanner) async throws -> Void) {
        guard !busy else { return }
        statusStep = step
        guard let scanner = simulatedScanner ?? endpoint.map({ ScannerClient(endpoint: $0) }) else {
            status = "Skanneria ei löytynyt. Kirjoita sen osoite asetuksiin."
            return
        }
        busy = true
        running = step
        progress = nil
        status = message
        job = Task {
            do {
                try await work(scanner)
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
