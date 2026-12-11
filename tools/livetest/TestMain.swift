import AppKit
import SwiftUI

/// A test copy of the app. It opens a saved preview and can act out a preview or a scan without the scanner.
/// Arguments: -previewPath <jpg>, -out <folder>, -openSettings YES, -simulate YES (a preview), -simulateScan YES (a scan).
/// Build and start it with tools/livetest.sh.
@main
struct LiveTestApp: App {
    @StateObject private var model = ScanModel()
    var body: some Scene {
        WindowGroup("Live") {
            ContentView(model: model)
                .frame(width: 1300, height: 900)
                .onAppear {
                    model.turns = QuarterTurns(1)
                    model.dpi = 300
                    model.folder = URL(fileURLWithPath: UserDefaults.standard.string(forKey: "out") ?? NSTemporaryDirectory())
                    if let path = UserDefaults.standard.string(forKey: "previewPath") { model.loadPreview(from: URL(fileURLWithPath: path)) }
                    model.settingsOpen = UserDefaults.standard.bool(forKey: "openSettings")
                    // Moves the read line in steps of 0.8 s, as the scanner sends blocks. Nothing talks to the scanner.
                    if UserDefaults.standard.bool(forKey: "simulateScan") {
                        Task { @MainActor in
                            try? await Task.sleep(nanoseconds: 1_500_000_000)
                            let boxes = model.boxes
                            let area = boxes.dropFirst().reduce(boxes[0].bounds) { $0.union($1.bounds) }
                            model.running = .scan
                            model.scanning = ScanModel.ScanProgress(ids: Set(boxes.map(\.id)), area: area, fraction: 0)
                            for step in 0...12 {
                                model.progress = Double(step) / 12
                                try? await Task.sleep(nanoseconds: 800_000_000)
                            }
                            model.scanning = nil
                            model.running = nil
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
    }
}
