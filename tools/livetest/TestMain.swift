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
                    // Moves the read line in steps of 0.8 s, as the scanner sends blocks. Nothing talks to the scanner.
                    if UserDefaults.standard.bool(forKey: "simulateScan") {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            // Without boxes there is nothing to scan. Show a message and do not stop the app.
                            let boxes = model.boxes
                            guard let first = boxes.first else {
                                model.status = "Testi: ei rajauksia, simuloitua skannausta ei tehty."
                                FileHandle.standardError.write(Data("livetest: no boxes, so no simulated scan\n".utf8))
                                return
                            }
                            let area = boxes.dropFirst().reduce(first.bounds) { $0.union($1.bounds) }
                            // Show the same label as the real scan.
                            model.statusStep = .scan
                            model.status = boxes.count > 1 ? "Skannataan \(boxes.count) kuvaa…" : "Skannataan…"
                            model.running = .scan
                            model.scanning = ScanModel.ScanProgress(ids: Set(boxes.map(\.id)), area: area, fraction: 0)
                            for step in 0...12 {
                                model.progress = Double(step) / 12
                                try? await Task.sleep(nanoseconds: 800_000_000)
                            }
                            withAnimation(.easeInOut(duration: 0.8)) { model.scanning = nil }
                            model.status = ""
                            model.running = nil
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
                                model.addToLibrary = { photos, _ in
                                    try await Task.sleep(nanoseconds: 300_000_000)
                                    return [:]
                                }
                                model.waiting = model.recent.prefix(count).reversed().map {
                                    PhotoLibrary.PendingPhoto(shown: $0.url, original: $0.url)
                                }
                            }
                        }
                    }
                    // Marks all found photos as scanned, with a copy of the preview as each file. The photos wait for Photos,
                    // and the Photos button does not touch the library. A click on a photo then opens its caption field.
                    if UserDefaults.standard.bool(forKey: "scannedPage"), let path = UserDefaults.standard.string(forKey: "previewPath") {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                            model.addToLibrary = { _, _ in
                                try await Task.sleep(nanoseconds: 300_000_000)
                                return [:]
                            }
                            var files: [URL] = []
                            for (number, box) in model.boxes.enumerated() {
                                let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("page-\(number + 1).jpg")
                                try? FileManager.default.removeItem(at: file)
                                try? FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: file)
                                model.scanned[box.id] = file
                                files.append(file)
                            }
                            model.waiting = files.map { PhotoLibrary.PendingPhoto(shown: $0, original: $0) }
                            model.addRecent(files)
                        }
                    }
                    if UserDefaults.standard.bool(forKey: "simulate") {
                        model.running = .preview
                        Task { @MainActor in
                            for step in 0...12 {
                                model.progress = Double(step) / 12
                                try? await Task.sleep(nanoseconds: 800_000_000)
                            }
                        }
                    }
                }
        }
        .defaultSize(width: 1180, height: 900)
    }
}
