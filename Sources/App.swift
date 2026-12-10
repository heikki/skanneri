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
                    .disabled(model.preview == nil || model.busy)
                Button("Skannaa") { model.scan() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.busy)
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
                .frame(minWidth: 260, idealWidth: 290, maxWidth: 360)
            VStack(spacing: 0) {
                PreviewCanvas(model: model)
                Divider()
                StatusBar(model: model)
            }
            .frame(minWidth: 420)
        }
        .toolbar {
            ToolbarItemGroup {
                Button { model.scanPreview() } label: { Label("Esikatselu", systemImage: "eye") }
                    .disabled(model.busy)
                Button { model.detect() } label: { Label("Tunnista kuvat", systemImage: "rectangle.on.rectangle") }
                    .disabled(model.preview == nil || model.busy)
                if model.busy {
                    Button(role: .cancel) { model.cancel() } label: { Label("Peruuta", systemImage: "xmark.circle") }
                } else {
                    Button { model.scan() } label: {
                        Label(model.boxes.count > 1 ? "Skannaa \(model.boxes.count) kuvaa" : "Skannaa",
                              systemImage: "scanner")
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonStyle(.borderedProminent)
                }
            }
        }
    }
}

struct StatusBar: View {
    @ObservedObject var model: ScanModel

    var body: some View {
        HStack(spacing: 10) {
            if model.busy {
                if let progress = model.progress {
                    ProgressView(value: progress).frame(width: 140)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            Text(model.status)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
            Spacer()
            if !model.lastSaved.isEmpty {
                Button("Näytä Finderissa") { model.revealLastSaved() }
                    .buttonStyle(.link)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

struct Sidebar: View {
    @ObservedObject var model: ScanModel

    var body: some View {
        Form {
            Section("Skannaus") {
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
            }

            Section("Kuvat (\(model.boxes.count))") {
                if model.boxes.isEmpty {
                    Text("Ilman rajausta skannataan koko lasi.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(model.boxes.enumerated()), id: \.element.id) { index, box in
                        BoxRow(model: model, index: index, box: box)
                    }
                    Button("Poista kaikki rajaukset", role: .destructive) {
                        model.boxes = []
                        model.selection = nil
                    }
                }
            }

            Section("Tallennus") {
                LabeledContent("Kansio") {
                    HStack {
                        Text(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .help(model.folder.path)
                        Button("Valitse…") { model.chooseFolder() }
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
                Text("Seuraava: \(String(format: "%@%04d.%@", model.prefix, model.nextNumber, model.format.fileExtension))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Skanneri") {
                TextField("Osoite", text: $model.host, prompt: Text(model.discovered.first ?? "esim. 192.168.86.51"))
                if !model.discovered.isEmpty {
                    Text("Löytyi verkosta: \(model.discovered.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Button("Testaa yhteys") { model.testConnection() }
                    .disabled(model.busy)
            }
        }
        .formStyle(.grouped)
    }
}

struct BoxRow: View {
    @ObservedObject var model: ScanModel
    let index: Int
    let box: CropBox

    var body: some View {
        let selected = model.selection == box.id
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Kuva \(index + 1)").fontWeight(selected ? .semibold : .regular)
                Spacer()
                Text(sizeText).foregroundStyle(.secondary).font(.caption)
                Button {
                    model.selection = box.id
                    model.deleteSelected()
                } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless)
                    .help("Poista rajaus")
            }
            if selected {
                HStack {
                    Text("Kulma")
                    Slider(value: angle, in: -15...15)
                    Text(String(format: "%.1f°", box.angle))
                        .monospacedDigit()
                        .frame(width: 44, alignment: .trailing)
                }
                .font(.caption)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { model.selection = box.id }
    }

    private var sizeText: String {
        let width = box.size.width / Double(Bed.unitsPerInch) * 2.54
        let height = box.size.height / Double(Bed.unitsPerInch) * 2.54
        return String(format: "%.1f × %.1f cm", width, height)
    }

    private var angle: Binding<Double> {
        Binding(
            get: { box.angle },
            set: { value in
                if let index = model.boxes.firstIndex(where: { $0.id == box.id }) {
                    model.boxes[index].angle = value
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
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            status = "Kuvaa ei voinut avata."
            return
        }
        preview = image
        boxes = []
        selection = nil
        if autoDetect { detect() } else { status = "Kuva avattu." }
    }
}
