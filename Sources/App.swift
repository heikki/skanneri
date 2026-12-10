import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct SkanneriApp: App {
    @StateObject private var model = ScanModel()

    init() {
        // A bare executable starts as a background process. Make it a normal app with a Dock icon.
        NSApplication.shared.setActivationPolicy(.regular)
    }

    var body: some Scene {
        WindowGroup("Skanneri") {
            ContentView(model: model)
                .frame(minWidth: 820, minHeight: 640)
                .onAppear {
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
                    .disabled(model.busy || model.preview == nil || model.allScanned)
                Divider()
                Button("Peruuta") { model.cancel() }
                    .keyboardShortcut(".")
                    .disabled(!model.busy)
            }
        }
    }
}

struct ContentView: View {
    @ObservedObject var model: ScanModel

    var body: some View {
        HSplitView {
            Sidebar(model: model)
                .frame(minWidth: 280, idealWidth: 310, maxWidth: 380)
            PreviewCanvas(model: model)
                .frame(minWidth: 560)
        }
    }
}

/// The side bar is the work queue from top to bottom: the settings, the preview,
/// the photos and the scan. The photos and the scan show only after a preview.
struct Sidebar: View {
    @ObservedObject var model: ScanModel

    var body: some View {
        Form {
            Section {
                DisclosureGroup(isExpanded: $model.settingsOpen) {
                    settings
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Asetukset").font(.headline)
                        if !model.settingsOpen {
                            Text(settingsSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.head)
                        }
                    }
                }
                .disabled(model.busy)
            } footer: {
                // The main buttons sit under a section, not in a box of their own.
                previewControls
            }

            if model.preview != nil {
                photos
            }
        }
        .formStyle(.grouped)
        .controlSize(.large)
        // A click on an empty place clears the selection. Rows and controls take their own clicks first.
        .onTapGesture { model.selection = nil }
    }

    // MARK: Steps

    @ViewBuilder
    private var photos: some View {
        Section {
            if model.boxes.contains(where: { $0.edges != nil }) {
                cropMargin
            }
            if model.boxes.isEmpty {
                Text("Ilman rajausta skannataan koko lasi.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(Array(model.boxes.enumerated()), id: \.element.id) { index, box in
                    BoxRow(model: model, index: index, box: box)
                }
            }
            if model.scanned.isEmpty {
                HStack {
                    Button("Tunnista kuvat") { model.detect() }
                        .hoverHighlight()
                        .disabled(!model.canDetect)
                        .help("Etsii esikatselusta valokuvat. Korvaa nykyiset rajaukset.")
                    if !model.boxes.isEmpty {
                        Button("Poista kaikki", role: .destructive) { model.clearBoxes() }
                            .hoverHighlight()
                            .disabled(model.busy)
                    }
                }
                .controlSize(.regular)
            }
        } header: {
            HStack {
                Text("Kuvat (\(model.boxes.count))")
                Spacer()
                Button { model.rotate(by: -1) } label: { Image(systemName: "rotate.left") }
                    .hoverHighlight()
                    .accessibilityLabel("Käännä vasemmalle")
                    .help("Käännä esikatselua vasemmalle (⌘L)")
                Button { model.rotate(by: 1) } label: { Image(systemName: "rotate.right") }
                    .hoverHighlight()
                    .accessibilityLabel("Käännä oikealle")
                    .help("Käännä esikatselua oikealle (⌘R)")
            }
            .buttonStyle(.borderless)
            .controlSize(.regular)
            .disabled(model.busy)
        } footer: {
            scanControls
        }
    }

    /// One slider for how close the detected boxes go, from inside the picture to a loose crop.
    /// The boxes in the preview follow the slider at once.
    private var cropMargin: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text("Rajaus")
                Spacer()
                Text(CropMargin.label(model.cropMargin))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            Slider(value: $model.cropMargin, in: CropMargin.range, step: 0.5) {
                Text("Rajaus")
            } minimumValueLabel: {
                Text("kuva").font(.caption)
            } maximumValueLabel: {
                Text("väljä").font(.caption)
            }
            .labelsHidden()
        }
        .controlSize(.regular)
        .disabled(model.busy || model.allScanned)
        .help("Vasemmalla rajaus menee kuvan sisäpuolelle. Keskellä se on paperin reunassa. Oikealla se jättää sivua ympärille.")
    }

    private var previewControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.running == .preview {
                wideButton("Peruuta", role: .cancel) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else {
                wideButton("Esikatselu") { model.scanPreview() }
                    .disabled(model.busy)
                    .help("Skannaa koko lasin nopeasti (⇧⌘P)")
            }
            StepStatus(model: model, step: .preview)
        }
        .padding(.top, 8)
    }

    private var scanControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.running == .scan {
                wideButton("Peruuta", role: .cancel) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else if model.allScanned {
                Text("Kaikki kuvat on skannattu. Aloita uusi sivu esikatselulla.")
                    .foregroundStyle(.secondary)
            } else {
                // After all boxes have their files, only a new preview starts again.
                let count = model.pendingBoxes.count
                wideButton(count > 1 ? "Skannaa \(count) kuvaa" : "Skannaa") { model.scan() }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
                    .help("Skannaa rajaukset valitulla tarkkuudella (⇧⌘S)")
            }
            StepStatus(model: model, step: .scan)
        }
        .padding(.top, 8)
    }

    // MARK: Settings

    private var settingsSummary: String {
        let file = String(format: "%@%04d.%@", model.prefix, model.nextNumber, model.format.fileExtension)
        let path = model.folder.appendingPathComponent(file).path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
        return "\(model.dpi) dpi · \(model.mode.label) · \(model.format.label)\n\(path)"
    }

    @ViewBuilder
    private var settings: some View {
        Picker("Tarkkuus", selection: $model.dpi) {
            ForEach(ScannerClient.resolutions, id: \.self) { Text("\($0) dpi").tag($0) }
        }
        Picker("Väritila", selection: $model.mode) {
            ForEach(ColorMode.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        Picker("Esikatselu", selection: $model.previewDpi) {
            ForEach([75, 100, 150], id: \.self) { Text("\($0) dpi").tag($0) }
        }
        Toggle("Tunnista kuvat esikatselun jälkeen", isOn: $model.autoDetect)
        LabeledContent("Kansio") {
            HStack {
                Text(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(model.folder.path)
                Button("Valitse…") { model.chooseFolder() }
                    .hoverHighlight()
            }
        }
        Picker("Muoto", selection: $model.format) {
            ForEach(FileFormat.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        TextField("Nimen alku", text: $model.prefix)
        Stepper(value: $model.nextNumber, in: 1...99999) {
            LabeledContent("Seuraava numero", value: "\(model.nextNumber)")
        }
        TextField("Skannerin osoite", text: $model.host, prompt: Text(model.discovered.first ?? "esim. 192.168.86.51"))
        if !model.discovered.isEmpty {
            Text("Löytyi verkosta: \(model.discovered.joined(separator: ", "))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        HStack {
            Button("Testaa yhteys") { model.testConnection() }
                .hoverHighlight()
            StepStatus(model: model, step: .connection)
        }
    }

    /// A button as wide as the side bar, for the main action of a step.
    private func wideButton(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .hoverHighlight()
    }
}

/// The progress of a step while the scanner works on it, then the result of the step.
struct StepStatus: View {
    @ObservedObject var model: ScanModel
    let step: ScanModel.Step

    var body: some View {
        if model.running == step {
            VStack(alignment: .leading, spacing: 6) {
                if let progress = model.progress {
                    ProgressView(value: progress)
                } else {
                    // The lamp warms up before the first lines come. The length is not known yet.
                    ProgressView().progressViewStyle(.linear)
                }
                text
            }
            .controlSize(.regular)
        } else if model.statusStep == step && !model.status.isEmpty {
            HStack {
                text
                if step == .scan && !model.lastSaved.isEmpty {
                    Spacer()
                    Button("Näytä Finderissa") { model.revealLastSaved() }
                        .buttonStyle(.link)
                        .hoverHighlight()
                        .fixedSize()
                }
            }
        }
    }

    private var text: some View {
        Text(model.status)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .help(model.status)
    }
}

struct BoxRow: View {
    @ObservedObject var model: ScanModel
    let index: Int
    let box: CropBox

    var body: some View {
        let selected = model.selection == box.id
        let file = model.scanned[box.id]
        let progress = model.scanning?.id == box.id ? model.scanning : nil
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let file {
                    Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Kuva \(index + 1)").fontWeight(selected ? .semibold : .regular)
                }
                if selected && !model.isLocked(box) {
                    // The selected row trades the size and the delete button for the angle.
                    Slider(value: angle, in: -15...15)
                        .controlSize(.small)
                        .help("Kallistus")
                    Text(String(format: "%.1f°", box.angle))
                        .font(.caption)
                        .monospacedDigit()
                        .frame(width: 40, alignment: .trailing)
                } else {
                    Spacer()
                    Text(sizeText).foregroundStyle(.secondary).font(.caption)
                    if !model.isLocked(box) {
                        Button {
                            model.selection = box.id
                            model.deleteSelected()
                        } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .hoverHighlight()
                            .help("Poista rajaus")
                    }
                }
            }
            if let progress {
                ProgressView(value: progress.fraction)
                    .controlSize(.small)
            }
        }
        .contentShape(Rectangle())
        // A click on the selected row clears the selection.
        .onTapGesture { model.selection = selected ? nil : box.id }
    }

    private var sizeText: String {
        var width = box.size.width / Double(Bed.unitsPerInch) * 2.54
        var height = box.size.height / Double(Bed.unitsPerInch) * 2.54
        if model.turns.swapsAxes { swap(&width, &height) }
        return String(format: "%.1f × %.1f cm", width, height)
    }

    private var angle: Binding<Double> {
        Binding(
            get: { box.angle },
            set: { value in
                if let index = model.boxes.firstIndex(where: { $0.id == box.id }) {
                    model.boxes[index].angle = value
                    model.boxes[index].edges = nil
                }
            })
    }
}

extension ScanModel {
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = "Valitse"
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
        }
    }

    /// Opens an image of the whole bed as the preview, for example an earlier scan.
    func openPreviewFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadPreview(from: url)
    }

    func loadPreview(from url: URL) {
        guard !busy else { return }
        statusStep = .preview
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            status = "Kuvaa ei voinut avata."
            return
        }
        preview = image
        lastSaved = []
        clearBoxes()
        if autoDetect { detect() } else { status = "" }
    }
}

/// Brightens a control while the pointer is over it.
struct HoverHighlight: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var state = HoverState()

    /// The hover state lives in an object because the build has no SwiftUI macro plugin for @State.
    final class HoverState: ObservableObject {
        @Published var hovering = false
    }

    func body(content: Content) -> some View {
        content
            .brightness(state.hovering && isEnabled ? 0.12 : 0)
            .animation(.easeOut(duration: 0.12), value: state.hovering)
            .onHover { state.hovering = $0 }
    }
}

extension View {
    func hoverHighlight() -> some View {
        modifier(HoverHighlight())
    }
}
