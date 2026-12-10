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
    @Published var progress: Double?
    @Published var busy = false
    @Published var discovered: [String] = []
    @Published var lastSaved: [URL] = []

    @Published var host: String { didSet { defaults.set(host, forKey: "host") } }
    @Published var dpi: Int { didSet { defaults.set(dpi, forKey: "dpi") } }
    @Published var previewDpi: Int { didSet { defaults.set(previewDpi, forKey: "previewDpi") } }
    @Published var mode: ColorMode { didSet { defaults.set(mode.rawValue, forKey: "mode") } }
    @Published var format: FileFormat { didSet { defaults.set(format.rawValue, forKey: "format") } }
    @Published var folder: URL { didSet { defaults.set(folder.path, forKey: "folder") } }
    @Published var prefix: String { didSet { defaults.set(prefix, forKey: "prefix") } }
    @Published var nextNumber: Int { didSet { defaults.set(nextNumber, forKey: "nextNumber") } }
    @Published var autoDetect: Bool { didSet { defaults.set(autoDetect, forKey: "autoDetect") } }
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
        turns = QuarterTurns(defaults.integer(forKey: "turns"))
        startBrowsing()
    }

    var selectedIndex: Int? {
        boxes.firstIndex { $0.id == selection }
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
        run("Yhdistetään…") { client in
            let name = try await client.modelName()
            self.status = name.isEmpty ? "Yhteys toimii." : "Yhteys toimii: \(name)."
        }
    }

    func scanPreview() {
        let request = ScanRequest(dpi: previewDpi, mode: .color, area: .full)
        run("Esikatsellaan…") { client in
            // A new preview starts a new page, so the link to the last saved files goes.
            self.lastSaved = []
            let result = try await client.scan(request) { lines, total in
                Task { @MainActor in self.progress = total > 0 ? min(1, Double(lines) / Double(total)) : nil }
            }
            self.preview = result.image
            self.boxes = []
            self.selection = nil
            if self.autoDetect {
                self.detect()
            } else {
                self.status = "Esikatselu valmis. Vedä rajaus hiirellä."
            }
        }
    }

    func detect() {
        guard let preview else { return }
        do {
            boxes = try AutoCrop.detect(in: preview)
            sortBoxes()
            selection = boxes.first?.id
            status = boxes.isEmpty ? "Kuvia ei löytynyt. Vedä rajaus hiirellä." : "Löytyi \(boxes.count) kuvaa."
        } catch {
            status = "Tunnistus epäonnistui: \(error.localizedDescription)"
        }
    }

    /// Scans each box at the chosen resolution. Without boxes, the app scans the whole bed.
    func scan() {
        let targets = boxes.isEmpty
            ? [CropBox(center: CGPoint(x: Double(Bed.width) / 2, y: Double(Bed.height) / 2),
                       size: CGSize(width: Bed.width, height: Bed.height))]
            : boxes
        let dpi = dpi
        let mode = mode
        let turns = turns
        run("Skannataan…") { client in
            var saved: [URL] = []
            for (index, box) in targets.enumerated() {
                let label = targets.count > 1 ? "Skannataan kuvaa \(index + 1)/\(targets.count)…" : "Skannataan…"
                self.status = label
                let area = box.bounds.expanded(by: BedRect.edgeMargin)
                let result = try await client.scan(ScanRequest(dpi: dpi, mode: mode, area: area)) { lines, total in
                    let part = total > 0 ? min(1, Double(lines) / Double(total)) : 0
                    Task { @MainActor in self.progress = (Double(index) + part) / Double(targets.count) }
                }
                guard let cropped = Output.crop(result, to: box), let image = turns.rotate(cropped) else {
                    throw ScannerError.badImage
                }
                var number = self.nextNumber
                let url = try Output.save(image, dpi: dpi, format: self.format, folder: self.folder,
                                          prefix: self.prefix, number: &number)
                self.nextNumber = number
                saved.append(url)
            }
            self.lastSaved = saved
            self.status = saved.count == 1 ? "Tallennettu \(saved[0].lastPathComponent)." : "Tallennettu \(saved.count) kuvaa."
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
        guard let index = selectedIndex else { return }
        boxes.remove(at: index)
        selection = nil
    }

    func revealLastSaved() {
        if lastSaved.isEmpty {
            NSWorkspace.shared.open(folder)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(lastSaved)
        }
    }

    private func run(_ message: String, _ work: @escaping @MainActor (ScannerClient) async throws -> Void) {
        guard !busy else { return }
        guard let endpoint else {
            status = "Skanneria ei löytynyt. Kirjoita sen osoite asetuksiin."
            return
        }
        busy = true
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
            progress = nil
        }
    }
}
