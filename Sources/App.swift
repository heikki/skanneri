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
                    .disabled(model.busy || model.boxes.isEmpty || model.allScanned)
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

/// The side bar is the work queue from top to bottom: the settings, the preview and the detection,
/// the photos and the scan. The photos and the scan show only when there are boxes to scan.
struct Sidebar: View {
    @ObservedObject var model: ScanModel

    var body: some View {
        Form {
            // The settings and the main buttons sit under an empty section, not in a box of their own.
            Section {
            } footer: {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(nsImage: NSApplication.shared.applicationIconImage)
                            .resizable()
                            .frame(width: 64, height: 64)
                        Text("Skanneri")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.bottom, 12)
                    settingsRow
                    Divider()
                        .padding(.top, 14)
                        .padding(.bottom, 6)
                    previewControls
                }
                .padding(.horizontal, -Self.footerInset)
            }

            // The scan needs at least one box, so the box and the scan button show only with boxes.
            // After all boxes are scanned, they go away from the side bar. The next step is then a new
            // preview or a new detection. The preview keeps the green boxes, which open their files.
            if !model.boxes.isEmpty && (!model.allScanned || model.running == .scan) {
                photos
            }
        }
        .formStyle(.grouped)
        .controlSize(.large)
        // A click on an empty place clears the selection. Rows and controls take their own clicks first.
        .onTapGesture { model.selection = nil }
    }

    // MARK: Steps

    /// The box holds only the photo rows, without a heading. The rows show how many photos there are.
    private var photos: some View {
        Section {
            ForEach(Array(model.boxes.enumerated()), id: \.element.id) { index, box in
                BoxRow(model: model, index: index, box: box)
            }
        } footer: {
            scanControls
        }
    }

    /// One slider for how close the detected boxes go, from inside the picture to a loose crop.
    /// The boxes in the preview follow the slider at once, so the slider needs no labels.
    /// The slider has the same width and right edge as the angle slider of a photo row.
    private var cropMargin: some View {
        HStack {
            Text("Rajaus")
            Spacer()
            // The binding rounds to half millimetres. A slider step would draw tick marks
            // that the angle slider above does not have.
            Slider(value: Binding(get: { model.cropMargin },
                                  set: { model.cropMargin = ($0 * 2).rounded() / 2 }),
                   in: CropMargin.range)
                .controlSize(.small)
                .labelsHidden()
                .frame(width: BoxRow.sliderWidth)
            Text(CropMargin.label(model.cropMargin))
                .font(.caption)
                .monospacedDigit()
                .frame(width: BoxRow.valueWidth, alignment: .trailing)
                // The value changes at once. An animation slides a new value in from the right edge.
                .transaction { $0.animation = nil }
        }
        // The footer reaches the box edges, so this inset puts the label and the slider
        // at the same places as the name and the angle slider inside the rows.
        .padding(.leading, Self.footerInset)
        .padding(.trailing, Self.footerInset + 1)
        .disabled(model.busy || model.allScanned)
        .help("Miinus menee kuvan reunan sisäpuolelle. Plus jättää sivua paperin reunan ympärille.")
    }

    /// The preview, the view rotation, the detection and the crop slider. The detection and the slider
    /// show only after a preview, and the slider only after a detection.
    /// A grouped form insets a section footer from the box edges by this amount.
    /// The footers take it back, so the outer edges of the buttons line up with the boxes.
    static let footerInset: CGFloat = 10

    /// The width of the two rotate buttons together, and of Poista kaikki below them.
    static let sideWidth: CGFloat = 112

    private var previewControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if model.running == .preview {
                    wideButton("Peruuta", role: .cancel) { model.cancel() }
                        .keyboardShortcut(.cancelAction)
                } else {
                    // Before the first preview, the preview is the next step, so its button is blue.
                    wideButton("Esikatselu") { model.scanPreview() }
                        .buttonStyle(PanelButtonStyle(prominent: model.preview == nil))
                        .disabled(model.busy)
                        .help("Skannaa koko lasin nopeasti (⇧⌘P)")
                }
                Group {
                    Button { model.rotate(by: -1) } label: {
                        // The turn puts the arrow head further in the direction of the rotation.
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 17, weight: .medium))
                            .rotationEffect(.degrees(-45))
                    }
                        .accessibilityLabel("Käännä vasemmalle")
                        .help("Käännä esikatselua vasemmalle (⌘L)")
                    Button { model.rotate(by: 1) } label: {
                        // The turn puts the arrow head further in the direction of the rotation.
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 17, weight: .medium))
                            .rotationEffect(.degrees(45))
                    }
                        .accessibilityLabel("Käännä oikealle")
                        .help("Käännä esikatselua oikealle (⌘R)")
                }
                .frame(width: (Self.sideWidth - 6) / 2)
                .hoverHighlight()
                .disabled(model.busy || model.preview == nil)
            }
            StepStatus(model: model, step: .preview)
            if model.preview != nil {
                HStack(spacing: 6) {
                    // After a scan, a new detection starts the same page again. The saved files stay.
                    wideButton("Tunnista kuvat") { model.detect() }
                        .disabled(!model.canDetect)
                        .help("Etsii esikatselusta valokuvat. Korvaa nykyiset rajaukset ja skannausmerkinnät.")
                    // The second button takes the width of the two rotate buttons above it.
                    // It stays in place without boxes, so the row does not change.
                    wideButton("Poista kaikki", role: .destructive) { model.clearBoxes() }
                        .frame(width: Self.sideWidth)
                        .disabled(model.busy || model.boxes.isEmpty)
                }
            }
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.top, 8)
    }

    /// The crop slider and the scan button under the photo box. The slider shows only after a detection.
    private var scanControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.boxes.contains(where: { $0.edges != nil }) {
                cropMargin
                    .font(.body)
                    .foregroundStyle(.primary)
                    .controlSize(.regular)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
            }
            if model.running == .scan {
                wideButton("Peruuta", role: .cancel) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else if !model.allScanned {
                // The green boxes show a finished page, so it needs no text.
                let count = model.pendingBoxes.count
                wideButton(count > 1 ? "Skannaa \(count) kuvaa" : "Skannaa") { model.scan() }
                    .buttonStyle(PanelButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.busy)
                    .help("Skannaa rajaukset valitulla tarkkuudella (⇧⌘S)")
            }
            StepStatus(model: model, step: .scan)
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.top, 8)
        .padding(.horizontal, -Self.footerInset)
    }

    // MARK: Settings

    /// The settings that change from page to page sit in one row as menus.
    /// The folder button opens the folder in Finder. The gear opens the other settings in a popover.
    /// The menus take the width of Esikatselu below them. The folder and gear buttons take the width
    /// of the rotate buttons, so the columns line up.
    private var settingsRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                chip("\(model.dpi) dpi", help: "Tarkkuus") {
                    Picker("Tarkkuus", selection: $model.dpi) {
                        ForEach(ScannerClient.resolutions, id: \.self) { Text("\($0) dpi").tag($0) }
                    }
                }
                chip(model.mode.label, help: "Väritila") {
                    Picker("Väritila", selection: $model.mode) {
                        ForEach(ColorMode.allCases) { Text($0.label).tag($0) }
                    }
                }
                chip(model.format.label, help: "Tiedostomuoto") {
                    Picker("Muoto", selection: $model.format) {
                        ForEach(FileFormat.allCases) { Text($0.label).tag($0) }
                    }
                }
            }
            Group {
                Button { NSWorkspace.shared.open(model.folder) } label: { Image(systemName: "folder") }
                    .help("Avaa kansio Finderissa: \(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                Button { model.settingsOpen.toggle() } label: { Image(systemName: "gearshape") }
                    .help("Muut asetukset")
                    .popover(isPresented: $model.settingsOpen, arrowEdge: .bottom) {
                        SettingsPopover(model: model)
                    }
            }
            .font(.system(size: 15, weight: .medium))
            .frame(width: (Self.sideWidth - 6) / 2)
            .hoverHighlight()
        }
        .buttonStyle(PanelButtonStyle())
        .disabled(model.busy)
    }

    /// A menu with the size and look of a side bar button. It shows its value.
    /// The menu lists the choices with a check mark on the current one.
    private func chip<Content: View>(_ title: String, help: String, @ViewBuilder content: () -> Content) -> some View {
        Menu {
            content()
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            Text(title)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .fixedSize()
        .frame(maxWidth: .infinity, minHeight: PanelButtonStyle.height)
        .background(RoundedRectangle(cornerRadius: PanelButtonStyle.cornerRadius, style: .continuous)
            .fill(Color.primary.opacity(0.09)))
        .contentShape(Rectangle())
        .hoverHighlight()
        .help(help)
    }

    /// A button as wide as the side bar, for the main action of a step.
    private func wideButton(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .hoverHighlight()
    }
}

/// The settings that seldom change: the preview, the files and the scanner.
struct SettingsPopover: View {
    @ObservedObject var model: ScanModel

    var body: some View {
        Form {
            Section("Esikatselu") {
                Picker("Tarkkuus", selection: $model.previewDpi) {
                    ForEach([75, 100, 150], id: \.self) { Text("\($0) dpi").tag($0) }
                }
                Toggle("Tunnista kuvat heti", isOn: $model.autoDetect)
            }
            Section("Tiedostot") {
                LabeledContent("Kansio") {
                    HStack {
                        Text(model.folder.lastPathComponent)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(model.folder.path)
                        Button("Valitse…") { model.chooseFolder() }
                    }
                }
                TextField("Nimen alku", text: $model.prefix)
                LabeledContent("Seuraava numero") {
                    HStack(spacing: 4) {
                        Text(String(format: "%04d", model.nextNumber)).monospacedDigit()
                        Stepper("Seuraava numero", value: $model.nextNumber, in: 1...99999)
                            .labelsHidden()
                    }
                }
            }
            Section("Skanneri") {
                TextField("Osoite", text: $model.host, prompt: Text(model.discovered.first ?? "esim. 192.168.86.51"))
                if !model.discovered.isEmpty {
                    Text("Löytyi verkosta: \(model.discovered.joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Testaa yhteys") { model.testConnection() }
                    StepStatus(model: model, step: .connection)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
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
            text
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

    /// The crop slider above the list lines up with the angle slider by these sizes.
    static let sliderWidth: CGFloat = 170
    static let valueWidth: CGFloat = 50

    var body: some View {
        let selected = model.selection == box.id
        let file = model.scanned[box.id]
        let progress = model.scanning?.ids.contains(box.id) == true ? model.scanning : nil
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                if let file {
                    Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("Kuva \(index + 1)")
                        .fontWeight(selected ? .semibold : .regular)
                }
                if let progress {
                    // While the scanner works, the row shows only the name and how far the scan line got.
                    // One pass reads all boxes, so each row fills while the scan line crosses its box.
                    Spacer()
                    let readTo = Double(progress.area.y) + Double(progress.area.height) * progress.fraction
                    let bounds = box.bounds
                    ScanBar(fraction: min(1, max(0, (readTo - Double(bounds.y)) / Double(max(1, bounds.height)))))
                        .frame(width: Self.sliderWidth)
                    Color.clear.frame(width: Self.valueWidth, height: 1)
                } else if selected && !model.isLocked(box) {
                    // The selected row trades the size and the delete button for the angle.
                    Spacer()
                    Slider(value: angle, in: -15...15)
                        .controlSize(.small)
                        .labelsHidden()
                        .frame(width: Self.sliderWidth)
                        .help("Kallistus")
                    Text(String(format: "%.1f°", box.angle))
                        .font(.caption)
                        .monospacedDigit()
                        .frame(width: Self.valueWidth, alignment: .trailing)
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
        }
        .contentShape(Rectangle())
        .onTapGesture {
            // A click on a scanned row shows its file in Finder.
            // A click on the selected row clears the selection.
            if let file {
                model.reveal(file)
            } else {
                model.selection = selected ? nil : box.id
            }
        }
        .help(file.map { "Näytä \($0.lastPathComponent) Finderissa" } ?? "")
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
        clearBoxes()
        if autoDetect { detect() } else { status = "" }
    }
}

/// The buttons under the boxes of the side bar. They have the same corners as the boxes,
/// and all of them have the same height.
struct PanelButtonStyle: ButtonStyle {
    static let height: CGFloat = 32
    /// The corner radius of a grouped form section.
    static let cornerRadius: CGFloat = 7
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        PanelButton(configuration: configuration, prominent: prominent)
    }

    private struct PanelButton: View {
        let configuration: ButtonStyleConfiguration
        let prominent: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: PanelButtonStyle.cornerRadius, style: .continuous)
            // A section footer gives a smaller font, so the label sets the body font again.
            configuration.label
                .font(.body)
                .lineLimit(1)
                .foregroundStyle(foreground)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: PanelButtonStyle.height)
                .background(shape.fill(fill))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.4)
        }

        private var foreground: Color {
            if prominent { return .white }
            return configuration.role == .destructive ? .red : .primary
        }

        private var fill: Color {
            let pressed = configuration.isPressed
            if prominent { return Color.accentColor.opacity(pressed ? 0.75 : 1) }
            return Color.primary.opacity(pressed ? 0.16 : 0.09)
        }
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

/// A thin bar that shows how far the scan line got over one box.
/// The system progress view animates each change and falls behind the line in the preview, so this bar draws the value at once.
struct ScanBar: View {
    let fraction: Double

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                Capsule().fill(Color.accentColor)
                    .frame(width: geometry.size.width * fraction)
            }
        }
        .frame(height: 4)
    }
}
