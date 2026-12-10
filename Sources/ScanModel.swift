import AppKit
import CoreGraphics
import Foundation
import Network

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
    @Published var progress: Double?
    @Published var busy = false
    @Published var discovered: [String] = []
    @Published var lastSaved: [URL] = []
    /// The file of each box that the app scanned. A scanned box is locked.
    @Published var scanned: [CropBox.ID: URL] = [:]
    /// The box that the scanner reads now, and how far it got.
    @Published var scanning: ScanProgress?

    struct ScanProgress: Equatable {
        var id: CropBox.ID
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
    @Published var autoDetect: Bool { didSet { defaults.set(autoDetect, forKey: "autoDetect") } }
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
        autoDetect = defaults.object(forKey: "autoDetect") as? Bool ?? true
        cropMargin = defaults.object(forKey: "cropMargin") as? Double ?? CropMargin.paperEdge
        turns = QuarterTurns(defaults.integer(forKey: "turns"))
        startBrowsing()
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

    /// Detection replaces the boxes. After a scan, only a new preview starts again.
    var canDetect: Bool {
        preview != nil && !busy && scanned.isEmpty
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
            // A new preview starts a new page, so the link to the last saved files goes.
            self.lastSaved = []
            let result = try await client.scan(request) { lines, total in
                Task { @MainActor in self.progress = total > 0 ? min(1, Double(lines) / Double(total)) : nil }
            }
            self.preview = result.image
            self.clearBoxes()
            if self.autoDetect {
                self.detect()
            } else {
                self.status = "Esikatselu valmis. Vedä rajaus hiirellä."
            }
        }
    }

    func detect() {
        guard let preview, canDetect else { return }
        statusStep = .preview
        do {
            boxes = try AutoCrop.detect(in: preview, margin: cropMargin)
            sortBoxes()
            selection = boxes.first?.id
            // The photo list shows what detection found. Only an empty result needs a word.
            status = boxes.isEmpty ? "Kuvia ei löytynyt. Vedä rajaus hiirellä." : ""
        } catch {
            status = "Tunnistus epäonnistui: \(error.localizedDescription)"
        }
    }

    /// Scans each box that has no file yet. Without boxes, the app scans the whole bed.
    func scan() {
        guard !busy, preview != nil else { return }
        if boxes.isEmpty {
            boxes = [CropBox(center: CGPoint(x: Double(Bed.width) / 2, y: Double(Bed.height) / 2),
                             size: CGSize(width: Bed.width, height: Bed.height))]
        }
        let targets = pendingBoxes
        guard !targets.isEmpty else { return }
        let dpi = dpi
        let mode = mode
        let turns = turns
        run(.scan, "Skannataan…") { client in
            var saved: [URL] = []
            for (index, box) in targets.enumerated() {
                let label = targets.count > 1 ? "Skannataan kuvaa \(index + 1)/\(targets.count)…" : "Skannataan…"
                self.status = label
                let area = box.bounds.expanded(by: BedRect.edgeMargin)
                self.scanning = ScanProgress(id: box.id, area: area, fraction: 0)
                let result = try await client.scan(ScanRequest(dpi: dpi, mode: mode, area: area)) { lines, total in
                    let part = total > 0 ? min(1, Double(lines) / Double(total)) : 0
                    Task { @MainActor in
                        self.progress = (Double(index) + part) / Double(targets.count)
                        if self.scanning?.id == box.id { self.scanning?.fraction = part }
                    }
                }
                guard let cropped = Output.crop(result, to: box), let image = turns.rotate(cropped) else {
                    throw ScannerError.badImage
                }
                var number = self.nextNumber
                let url = try Output.save(image, dpi: dpi, format: self.format, folder: self.folder,
                                          prefix: self.prefix, number: &number)
                self.nextNumber = number
                self.scanned[box.id] = url
                saved.append(url)
            }
            self.scanning = nil
            self.lastSaved = saved
            self.status = saved.count == 1 ? "Tallennettu \(saved[0].lastPathComponent)." : "Tallennettu \(saved.count) kuvaa."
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

    func revealLastSaved() {
        if lastSaved.isEmpty {
            NSWorkspace.shared.open(folder)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(lastSaved)
        }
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
            } catch is CancellationError {
                status = "Peruttu."
            } catch {
                status = error.localizedDescription
            }
            busy = false
            running = nil
            progress = nil
            scanning = nil
        }
    }
}
