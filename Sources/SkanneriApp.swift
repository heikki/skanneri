import AppKit
import SwiftUI

@main
struct SkanneriApp: App {
    @State private var model = ScanModel()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    /// The title of the window. A build that is not a clean commit of origin/master shows that it is a temporary version.
    static let title: String = {
        let mark = Bundle.main.object(forInfoDictionaryKey: "SkanneriBuildMark") as? String ?? ""
        return mark.isEmpty ? "Skanneri" : "Skanneri – väliaikainen (\(mark))"
    }()

    init() {
        // A bare executable starts as a background process. Make it a normal app with a Dock icon.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup(Self.title) {
            ContentView(model: model)
                .frame(minWidth: 820, minHeight: 640)
                .onAppear {
                    delegate.model = model
                    NSApplication.shared.activate()
                    // "-previewFile <path>" opens an image as the preview. This helps to test without the scanner.
                    // A bare path does not work: AppKit takes it as a document and then opens no window.
                    if let path = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)["previewFile"] as? String {
                        model.loadPreview(from: URL(fileURLWithPath: path))
                    }
                }
        }
        .defaultSize(width: 1180, height: 900)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Avaa kuva esikatseluksi…") { model.openPreviewFile() }
                    .keyboardShortcut("o")
                // The left and right arrow keys do the same. The items have no shortcut,
                // because a shortcut of a menu item takes the arrow keys also from the text fields.
                Button("Edellinen kuva kansiossa") { model.openNeighbourFile(-1) }
                    .disabled(model.previewFile == nil || model.busy)
                Button("Seuraava kuva kansiossa") { model.openNeighbourFile(1) }
                    .disabled(model.previewFile == nil || model.busy)
            }
            CommandMenu("Skannaus") {
                Button("Esikatselu") { model.scanPreview() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                    .disabled(model.busy)
                Button("Tunnista kuvat") { model.detect() }
                    .keyboardShortcut("d", modifiers: [.command, .shift])
                    .disabled(!model.canDetect)
                Divider()
                Button("Käännä vasemmalle") { model.rotate(by: -1) }
                    .keyboardShortcut("l")
                    .disabled(model.busy)
                Button("Käännä oikealle") { model.rotate(by: 1) }
                    .keyboardShortcut("r")
                    .disabled(model.busy)
                Divider()
                Button("Skannaa") { model.scan() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.busy || model.page.boxes.isEmpty || model.page.allScanned)
                Divider()
                Button("Peruuta") { model.cancel() }
                    .keyboardShortcut(".")
                    .disabled(!model.busy)
            }
        }
    }
}

/// Sends the waiting photos to Photos before the app ends.
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: ScanModel?

    /// The app ends after Photos has the photos. When the sending fails, the photos wait for the next start of the app.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !model.handoff.waiting.isEmpty || model.editingCaption != nil else {
            return .terminateNow
        }
        Task { @MainActor in
            await model.sendWaiting(showProblems: false)
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
