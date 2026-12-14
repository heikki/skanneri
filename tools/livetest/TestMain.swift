import AppKit
import SwiftUI

/// A test copy of the app. It opens a saved preview and can act out a preview or a scan without the scanner.
/// Arguments: -previewPath <jpg>, -out <folder>, -openSettings YES, -simulate YES (a preview), -simulateScan YES (a scan),
/// -recentScans <counts> (scans that saved this number of files each, with the preview as each file, for example 3,6),
/// -scannedPage YES (all found photos are scanned and wait for Photos).
/// Build and start it with tools/livetest.sh.
@main
struct LiveTestApp: App {
    @StateObject private var model = ScanModel()
    var body: some Scene {
        WindowGroup("Live") {
            ContentView(model: model)
                // The test window has the same sizes as the window of the app.
                .frame(minWidth: 820, minHeight: 640)
                .onAppear {
                    model.turns = QuarterTurns(1)
                    model.dpi = 300
                    model.folder = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "out") ?? NSTemporaryDirectory())
                    if let path = UserDefaults.standard.string(forKey: "previewPath") {
                        if FileManager.default.fileExists(atPath: path) {
                            model.loadPreview(from: URL(fileURLWithPath: path))
                        } else {
                            // tools/livetest.sh makes the path absolute. A relative path does not work here, because the folder of the app is /.
                            model.status = "Testi: esikatselua ei löytynyt: \(path)"
                            FileHandle.standardError.write(Data("livetest: preview not found: \(path)\n".utf8))
                        }
                    }
                    model.settingsOpen = UserDefaults.standard.bool(forKey: "openSettings")
                    // A preview or a scan reads the loaded preview with the simulated scanner. Nothing talks to the scanner.
                    // The simulated scanner sends a block each 0.8 s, as the real scanner does.
                    // The handoff does not touch the Photos library.
                    if let preview = model.preview {
                        model.simulatedScanner = SimulatedScanner(preview: preview)
                    }
                    model.handoff.checkLibrary = { _ in }
                    model.handoff.library = { _, _ in
                        try await Task.sleep(nanoseconds: 300_000_000)
                        return [:]
                    }
                    // The scan runs the real path of the app: the scan, the cuts, the files and the handoff.
                    if UserDefaults.standard.bool(forKey: "simulateScan") {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            // Without boxes there is nothing to scan. Show a message and do not stop the app.
                            guard !model.pendingBoxes.isEmpty, model.simulatedScanner != nil else {
                                model.status = "Testi: ei rajauksia, simuloitua skannausta ei tehty."
                                FileHandle.standardError.write(Data("livetest: no boxes, so no simulated scan\n".utf8))
                                return
                            }
                            model.scan()
                        }
                    }
                    if let counts = UserDefaults.standard.string(forKey: "recentScans"),
                       let path = UserDefaults.standard.string(forKey: "previewPath"),
                       FileManager.default.fileExists(atPath: path) {
                        Task { @MainActor in
                            // Each file needs its own name, because the strip knows a print by its file.
                            var number = 0
                            for count in counts.split(separator: ",").compactMap({ Int($0) }) {
                                let files = (0..<count).map { _ -> URL in
                                    number += 1
                                    let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("recent-\(number).jpg")
                                    try? FileManager.default.removeItem(at: file)
                                    try? FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: file)
                                    return file
                                }
                                model.addRecent(files)
                                try? await Task.sleep(nanoseconds: UInt64(count) * 300_000_000 + 1_000_000_000)
                            }
                            // Makes the photos of the last scan wait to go to Photos. The button then does not touch the library.
                            if UserDefaults.standard.bool(forKey: "waitForPhotos"), let count = Int(counts.split(separator: ",").last ?? "") {
                                try? await model.handoff.accept(model.recent.prefix(count).reversed().map(\.url), keepsFiles: true)
                            }
                        }
                    }
                    // Marks all found photos as scanned, with a copy of the preview as each file. The photos wait for Photos,
                    // and the Photos button does not touch the library. A click on a photo then opens its caption field.
                    if UserDefaults.standard.bool(forKey: "scannedPage"), let path = UserDefaults.standard.string(forKey: "previewPath") {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                            var files: [URL] = []
                            for (number, box) in model.boxes.enumerated() {
                                let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("page-\(number + 1).jpg")
                                try? FileManager.default.removeItem(at: file)
                                try? FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: file)
                                model.scanned[box.id] = file
                                files.append(file)
                            }
                            try? await model.handoff.accept(files, keepsFiles: true)
                            model.addRecent(files)
                        }
                    }
                    // A preview with the simulated scanner. The loaded preview goes, and the new preview grows as the scanner reads it.
                    if UserDefaults.standard.bool(forKey: "simulate"), model.simulatedScanner != nil {
                        model.scanPreview()
                    }
                }
        }
        .defaultSize(width: 1180, height: 900)
    }
}
