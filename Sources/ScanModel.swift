import AppKit
import CoreGraphics
import Foundation
import Network
import SwiftUI

/// The state of the app: the settings, the preview, the crop boxes and the running job.
@MainActor
final class ScanModel: ObservableObject {
    @Published var preview: CGImage?
    @Published var boxes: [CropBox] = []
    @Published var selection: CropBox.ID?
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
    /// The file that Quick Look shows now.
    @Published var quickLook: URL?
    /// True when the last job with the scanner ended in an error.
    @Published var lastFailed = false
    /// The file of each box that the app scanned. A scanned box is locked.
    @Published var scanned: [CropBox.ID: URL] = [:]
    /// The boxes that the scanner reads now, and how far it got.
    @Published var scanning: ScanProgress?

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
    @Published var mode: ColorMode { didSet { defaults.set(mode.rawValue, forKey: "mode") } }
    @Published var format: FileFormat { didSet { defaults.set(format.rawValue, forKey: "format") } }
    @Published var folder: URL { didSet { defaults.set(folder.path, forKey: "folder") } }
    @Published var prefix: String { didSet { defaults.set(prefix, forKey: "prefix") } }
    @Published var nextNumber: Int { didSet { defaults.set(nextNumber, forKey: "nextNumber") } }
    @Published var cropMargin: Double {
        didSet {
            defaults.set(cropMargin, forKey: "cropMargin")
            applyCropMargin()
        }
    }
    @Published var turns: QuarterTurns { didSet { defaults.set(turns.count, forKey: "turns") } }

    private let defaults = UserDefaults.standard
    private var browser: NWBrowser?
    private var job: Task<Void, Never>?

    init() {
        host = defaults.string(forKey: "host") ?? ""
        dpi = defaults.object(forKey: "dpi") as? Int ?? 600
        previewDpi = defaults.object(forKey: "previewDpi") as? Int ?? 75
        mode = ColorMode(rawValue: defaults.string(forKey: "mode") ?? "") ?? .color
        format = FileFormat(rawValue: defaults.string(forKey: "format") ?? "") ?? .jpeg
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
        folder = URL(fileURLWithPath: defaults.string(forKey: "folder") ?? desktop.appendingPathComponent("skannauksia").path)
        prefix = defaults.string(forKey: "prefix") ?? "skannaus-"
        nextNumber = defaults.object(forKey: "nextNumber") as? Int ?? 1
        cropMargin = defaults.object(forKey: "cropMargin") as? Double ?? CropMargin.paperEdge
        turns = QuarterTurns(defaults.integer(forKey: "turns"))
        startBrowsing()
    }

    /// Adds saved files to the front of the recent list one at a time, so each print drops in on its own.
    /// The small images are made away from the main thread.
    private func addRecent(_ files: [URL]) {
        Task {
            for file in files {
                let scan = await Task.detached(priority: .utility) { RecentScan(url: file) }.value
                withAnimation(.spring(duration: 0.45, bounce: 0.25)) {
                    recent.insert(scan, at: 0)
                }
                try? await Task.sleep(for: .milliseconds(220))
            }
        }
    }

    var selectedIndex: Int? {
        boxes.firstIndex { $0.id == selection }
    }

    /// The boxes that wait for a scan.
    var pendingBoxes: [CropBox] {
        boxes.filter { scanned[$0.id] == nil }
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

    func scanPreview() {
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
            self.clearBoxes()
            // The detection takes almost no time, so it always runs after a preview.
            self.findBoxes()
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
        findBoxes()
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
        let label = targets.count > 1 ? "Skannataan \(targets.count) kuvaa…" : "Skannataan…"
        run(.scan, label) { client in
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
            self.scanning = nil
            for box in targets {
                guard let cropped = Output.crop(result, to: box), let image = turns.rotate(cropped) else {
                    throw ScannerError.badImage
                }
                var number = self.nextNumber
                let url = try Output.save(image, dpi: dpi, format: self.format, folder: self.folder,
                                          prefix: self.prefix, number: &number)
                self.nextNumber = number
                self.scanned[box.id] = url
            }
            // The green boxes and file names show the result, so the status stays empty.
            self.status = ""
            self.addRecent(targets.compactMap { self.scanned[$0.id] })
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

    func deleteSelected() {
        guard let index = selectedIndex, !isLocked(boxes[index]) else { return }
        boxes.remove(at: index)
        selection = nil
    }

    /// Removes all boxes and their scan marks.
    func clearBoxes() {
        guard !busy else { return }
        // A new preview calls this too, so it must clear the scan marks.
        boxes = []
        scanned = [:]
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

/// Moves a value from step to step at an even speed. Each move takes as long as the time between
/// the last two steps, so the next step usually comes just when the move ends. The value never passes the last step.
@MainActor
final class ProgressSmoother {
    private var from = 0.0
    private var to = 0.0
    private var start = Date()
    private var duration = 0.3
    private var lastStep: Date?

    func set(_ value: Double, at now: Date = Date()) {
        if value < to {
            // A new job starts from the beginning.
            reset()
        }
        from = self.value(at: now)
        to = value
        start = now
        if let lastStep {
            duration = min(max(now.timeIntervalSince(lastStep), 0.05), 2)
        }
        lastStep = now
    }

    func reset() {
        from = 0
        to = 0
        lastStep = nil
        duration = 0.3
    }

    func value(at date: Date) -> Double {
        let t = min(max(date.timeIntervalSince(start) / duration, 0), 1)
        return from + (to - from) * t
    }
}
