import AppKit
import SwiftUI
import QuickLook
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
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HSplitView {
            Sidebar(model: model)
                .frame(minWidth: 280, idealWidth: 310, maxWidth: 380)
            PreviewCanvas(model: model)
                .frame(minWidth: 560)
        }
        // The prints and the scanned rows open their files here when the photos are not in the Photos library.
        // The arrow keys go through the other photos of the session.
        .quickLookPreview($model.quickLook, in: model.recent.map(\.url))
        .onAppear { model.undoManager = undoManager }
        .onChange(of: undoManager) { _, manager in model.undoManager = manager }
    }
}

/// The side bar is the work queue from top to bottom: the settings, the preview and the detection,
/// the photos and the scan. The photos and the scan show only when there are boxes to scan.
struct Sidebar: View {
    @ObservedObject var model: ScanModel
    /// The photo row whose caption field has the focus.
    @FocusState private var captionFocus: CropBox.ID?

    /// The inset of a row in a grouped form, and the corner radius of its box, in points.
    static let rowInset: CGFloat = 10
    static let boxCornerRadius: CGFloat = 8

    var body: some View {
        VStack(spacing: 0) {
            form
            Divider()
            ScannerStatus(model: model)
        }
    }

    private var form: some View {
        Form {
            // The settings and the main buttons sit under an empty section, not in a box of their own.
            Section {
            } footer: {
                VStack(spacing: 0) {
                    RecentStrip(model: model)
                        .padding(.top, 6)
                        .padding(.bottom, 26)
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
    /// A box from an earlier scan has no row. A row keeps the number of its box in reading order.
    private var photos: some View {
        Section {
            // All photo rows go in one form row, so the rows have no separators and no gaps between them.
            // The band of a selected or hovered row then reaches the next row.
            let rows = Array(model.boxes.enumerated()).filter { model.hasRow($0.element) }
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.element.id) { place, row in
                        let (index, box) = row
                        // Return in a caption field goes to the caption of the next photo. It does not start the scan.
                        let next = place + 1 < rows.count ? rows[place + 1].element.id : nil
                        BoxRow(model: model, index: index, box: box, focus: $captionFocus, next: next)
                    }
                }
                // The rows reach the edges of the grouped box, so a band fills the box from side to side.
                // The first and the last band reach its top and bottom, inside its round corners.
                .clipShape(RoundedRectangle(cornerRadius: Self.boxCornerRadius, style: .continuous))
                .padding(-Self.rowInset)
            }
        } footer: {
            scanControls
        }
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
                        // The next step is a preview before the first page, and after all photos of a page are scanned.
                        .buttonStyle(PanelButtonStyle(prominent: model.preview == nil
                            || (model.allScanned && model.running != .scan)))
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
            // The buttons show once the preview is complete, not while it grows.
            if model.preview != nil && model.running != .preview {
                HStack(spacing: 6) {
                    // After a scan, a new detection starts the same page again. The saved files stay.
                    wideButton("Tunnista kuvat") { model.detect() }
                        .disabled(!model.canDetect)
                        .help("Etsii esikatselusta valokuvat. Korvaa nykyiset rajaukset ja skannausmerkinnät.")
                    // The second button takes the width of the two rotate buttons above it.
                    // It stays in place without boxes, so the row does not change.
                    wideButton("Poista kaikki", role: .destructive) { model.undoable("Poista kaikki") { model.clearBoxes() } }
                        .frame(width: Self.sideWidth)
                        .disabled(model.busy || model.boxes.isEmpty)
                }
            }
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.top, 8)
    }

    /// The scan button under the photo box.
    private var scanControls: some View {
        VStack(alignment: .leading, spacing: 8) {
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
        // The gap above the scan button is as large as the gap above the photo box.
        .padding(.top, 20)
        .padding(.horizontal, -Self.footerInset)
    }

    // MARK: Settings

    /// The settings that change from page to page sit in one row as menus.
    /// The folder button opens the folder in Finder, or the Photos app when only the Photos library keeps the photos. The gear opens the other settings in a popover.
    /// The menus take the width of Esikatselu below them. The folder and gear buttons take the width
    /// of the rotate buttons, so the columns line up.
    /// Sends the waiting photos to Photos. Without waiting photos, the button opens Photos.
    /// A badge shows the number of waiting photos.
    private var photosButton: some View {
        let count = model.waiting.count
        return Button {
            if count > 0 { model.sendToPhotos() } else { PhotoLibrary.open() }
        } label: {
            Image(systemName: "photo.on.rectangle")
                .overlay(alignment: .topTrailing) {
                    if count > 0 {
                        Text("\(count)")
                            .font(.system(size: 10, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .frame(minWidth: 16, minHeight: 16)
                            .background(Capsule().fill(Color.accentColor))
                            .offset(x: 11, y: -9)
                    }
                }
        }
        .disabled(model.sending)
        .accessibilityLabel(count > 0 ? "Siirrä Kuviin" : "Avaa Kuvat")
        .help(count > 0 ? (count > 1 ? "Siirrä \(count) kuvaa Kuviin" : "Siirrä kuva Kuviin") : "Avaa Kuvat")
    }

    private var settingsRow: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                chip("\(model.dpi) dpi", help: "Tarkkuus") {
                    Picker("Tarkkuus", selection: $model.dpi) {
                        ForEach(ScannerClient.resolutions, id: \.self) { Text("\($0) dpi").tag($0) }
                    }
                }
                autoButton
            }
            Group {
                // Photos that wait to go to Photos turn the button into the Photos button, also when the folder keeps the photos.
                if model.destination.keepsFiles && model.waiting.isEmpty {
                    Button { NSWorkspace.shared.open(model.folder) } label: { Image(systemName: "folder") }
                        .help("Avaa kansio Finderissa: \(model.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~"))")
                } else {
                    photosButton
                }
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
        // A minimum width of zero lets the chip and the mode switch share the row in equal parts.
        // Without it, the row gives the chip more room when the switch changes.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: PanelButtonStyle.height)
        .background(RoundedRectangle(cornerRadius: PanelButtonStyle.cornerRadius, style: .continuous)
            .fill(Color.primary.opacity(0.09)))
        .contentShape(Rectangle())
        .hoverHighlight()
        .help(help)
    }

    /// Chooses between the automatic steps (Auto) and the manual work (M), as the mode dial of a camera does.
    private var autoButton: some View {
        ModeSwitch(auto: $model.auto)
            .frame(minWidth: 0, maxWidth: .infinity)
            .frame(height: PanelButtonStyle.height)
            .help(model.auto
                  ? "Auto: sovellus tunnistaa kuvat esikatselun jälkeen ja valitsee kunkin kuvan värikorjauksen."
                  : "Manuaali: rajaa kuvat itse tai paina Tunnista kuvat, ja valitse värikorjaus kuvariviltä.")
    }

    /// A button as wide as the side bar, for the main action of a step.
    private func wideButton(_ title: String, role: ButtonRole? = nil, action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            Text(title).frame(maxWidth: .infinity)
        }
        .hoverHighlight()
    }
}

/// The photos of this session as a row of small prints, newest first, on a strip of film negative.
/// The strip shows all photos of the last scan. When they are more than `slots`, the prints come closer together and overlap.
/// Before the first scan, only the film shows. A click on a print opens it in Quick Look,
/// and the arrow keys then go through the other photos of the session.
struct RecentStrip: View {
    @ObservedObject var model: ScanModel
    /// The number of prints that the strip shows at the least.
    static let slots = 5
    static let height: CGFloat = 64

    /// How far the film reaches past the strip on each side.
    static let filmOverhang: CGFloat = 40
    /// A small tilt for each photo, so the prints look laid down by hand.
    private static let tilts: [Double] = [-4, 3, -2, 4, -3]
    var body: some View {
        ZStack {
            // The film runs past the strip and is cut off at the same line as the edges of the buttons.
            // The frames do not follow the prints. The prints lie loosely on the film.
            FilmStrip()
                .frame(height: Self.height - 6)
                .padding(.horizontal, -Self.filmOverhang)
                .rotationEffect(.degrees(-1.5))
                .opacity(0.6)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            prints
        }
        .frame(height: Self.height + 8)
    }

    /// The prints have their own identity, so a new print drops in and the older ones slide to the right.
    private var prints: some View {
        GeometryReader { geometry in
            let count = max(Self.slots, model.lastScanCount)
            let width = geometry.size.width / CGFloat(count)
            HStack(spacing: 0) {
                ForEach(Array(model.recent.prefix(count).enumerated()), id: \.element.id) { slot, scan in
                    photoPrint(scan.thumbnail.map { Image(decorative: $0, scale: 1) }, aspect: aspect(of: scan))
                        .overlay(FirstClick { model.open(scan.url) })
                        .contextMenu {
                            Button("Kuvateksti…") { model.captionFile = scan.url }
                            OpenMenu(model: model, file: scan.url)
                        }
                        .hoverHighlight()
                        .help(captionHelp(scan.url))
                        .popover(isPresented: Binding(
                            get: { model.captionFile == scan.url },
                            set: { if !$0 && model.captionFile == scan.url { model.captionFile = nil } }),
                                 arrowEdge: .bottom) {
                            CaptionEditor(model: model, file: scan.url)
                        }
                        .rotationEffect(.degrees(tilt(of: slot)))
                        .frame(width: width)
                        // A newer print lies on top of an older one.
                        .zIndex(Double(-slot))
                        // A print that goes to Photos flies into the Photos button below the strip.
                        .modifier(FlyAway(offset: model.flying.contains(scan.url)
                            ? flight(from: slot, width: width, stripWidth: geometry.size.width) : .zero))
                        .transition(.asymmetric(insertion: .scale(scale: 1.5).combined(with: .opacity),
                                                removal: .opacity))
                }
                Spacer(minLength: 0)
            }
            .frame(height: geometry.size.height)
        }
    }

    /// The help of a print shows the caption of the photo under the file name.
    private func captionHelp(_ file: URL) -> String {
        let caption = model.caption(of: file)
        return caption.isEmpty ? file.lastPathComponent : file.lastPathComponent + "\n" + caption
    }

    /// The way from a print to the Photos button. The button is the third from the right edge of the settings row,
    /// and the row is below the strip.
    private func flight(from slot: Int, width: CGFloat, stripWidth: CGFloat) -> CGSize {
        let button = (Sidebar.sideWidth - 6) / 2
        let target = CGPoint(x: stripWidth - button - 6 - button / 2, y: Self.height + 8 + 26 + 16)
        let start = CGPoint(x: (CGFloat(slot) + 0.5) * width, y: (Self.height + 8) / 2)
        return CGSize(width: target.x - start.x, height: target.y - start.y)
    }

    /// A photo keeps its tilt when newer photos push it to the right.
    private func tilt(of slot: Int) -> Double {
        Self.tilts[(model.recent.count - 1 - slot) % Self.tilts.count]
    }

    private func aspect(of scan: RecentScan) -> CGFloat {
        guard let image = scan.thumbnail, image.height > 0 else { return 0.75 }
        return CGFloat(image.width) / CGFloat(image.height)
    }

    /// A print with a white border and a soft shadow. The longer side fits in the strip height.
    private func photoPrint(_ image: Image?, aspect: CGFloat) -> some View {
        let long = Self.height - 8
        let size = aspect >= 1
            ? CGSize(width: long, height: long / aspect)
            : CGSize(width: long * aspect, height: long)
        return Group {
            if let image {
                image.resizable()
            } else {
                LinearGradient(colors: [Color(white: 0.55), Color(white: 0.35)], startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(width: size.width, height: size.height)
        .padding(3)
        .background(Color(white: 0.95))
        .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
        .contentShape(Rectangle())
    }
}

/// Moves a print to a point and makes it small, as if it goes into a button.
struct FlyAway: ViewModifier {
    let offset: CGSize

    func body(content: Content) -> some View {
        let flying = offset != .zero
        content
            .scaleEffect(flying ? 0.2 : 1)
            .offset(offset)
            .opacity(flying ? 0.2 : 1)
    }
}

/// A field for the caption of a saved photo, under its print in the strip.
/// Return saves the caption and closes the field. The caption is saved also when the field closes in another way.
struct CaptionEditor: View {
    @ObservedObject var model: ScanModel
    let file: URL
    @StateObject private var draft = Draft()
    @FocusState private var focused: Bool

    /// The text lives in an object because the build has no SwiftUI macro plugin for @State.
    final class Draft: ObservableObject {
        @Published var text = ""
    }

    var body: some View {
        TextField("Kuvateksti", text: $draft.text, prompt: Text("Kuvateksti"))
            .labelsHidden()
            .textFieldStyle(.plain)
            .focused($focused)
            .frame(width: 280)
            .padding(10)
            .onAppear {
                draft.text = model.caption(of: file)
                focused = true
            }
            .onSubmit {
                model.setCaption(draft.text, of: file)
                model.captionFile = nil
            }
            .onDisappear { model.setCaption(draft.text, of: file) }
    }
}

/// A strip of colour negative film: an orange-brown band with sprocket holes along both edges
/// and a row of frames between them. The frames are mostly see-through, so they come near the colour of the ground.
/// The frames and the holes have a fixed size. A wider strip shows more of the film, not wider frames.
/// The film is fixed at its middle, so it shows or hides the same amount at both ends.
struct FilmStrip: View {
    var body: some View {
        Canvas { context, size in
            let base = Color(red: 0.42, green: 0.25, blue: 0.13)
            let hole = Color(red: 0.12, green: 0.08, blue: 0.05)

            // The frames fill the band between the two margins. The even-odd rule leaves each frame open,
            // and a faint layer of the base colour then tints it.
            let margin = size.height * 0.16
            let gap: CGFloat = 4
            let frameHeight = size.height - 2 * margin - 4
            let width = frameHeight * 1.3
            // One frame sits at the middle. The others repeat from there to both ends.
            let period = width + gap
            var openings = Path()
            var left = (size.width / 2 - width / 2).truncatingRemainder(dividingBy: period) - period
            while left < size.width {
                openings.addPath(Path(roundedRect: CGRect(x: left, y: margin + 2, width: width, height: frameHeight),
                                      cornerRadius: 2))
                left += period
            }
            var band = Path(CGRect(origin: .zero, size: size))
            band.addPath(openings)
            context.fill(band, with: .color(base), style: FillStyle(eoFill: true))
            context.fill(openings, with: .color(base.opacity(0.35)))

            // The sprocket holes sit in a margin along each long edge.
            let holeSize = CGSize(width: margin * 0.7, height: margin * 0.55)
            let pitch = holeSize.width * 2
            var x = (size.width / 2 - holeSize.width / 2).truncatingRemainder(dividingBy: pitch) - pitch
            while x < size.width {
                for y in [(margin - holeSize.height) / 2, size.height - (margin + holeSize.height) / 2] {
                    let rect = CGRect(origin: CGPoint(x: x, y: y), size: holeSize)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(hole))
                }
                x += pitch
            }
        }
    }
}

/// A line at the bottom of the side bar: the scanner and its state.
/// The state comes from Bonjour and from the last job, so the app sends nothing to the scanner for it.
struct ScannerStatus: View {
    @ObservedObject var model: ScanModel

    /// A click on the line tests the connection. The dot and the state then show the result.
    var body: some View {
        Button { model.testConnection() } label: {
            HStack(spacing: 8) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                Text(name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                Text(state)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverHighlight()
        .disabled(model.busy)
        .help(help)
    }

    /// The result of the last connection test, or what a click does.
    private var help: String {
        if model.statusStep == .connection && model.running == nil && !model.status.isEmpty {
            return model.status
        }
        return "Testaa yhteys: \(model.discovered.first ?? model.host)"
    }

    /// The Bonjour name without the serial number in brackets, or the typed address.
    private var name: String {
        if let found = model.discovered.first {
            return found.replacingOccurrences(of: #"\s*\(.*\)$"#, with: "", options: .regularExpression)
        }
        let typed = model.host.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? "Skanneri" : typed
    }

    private var state: String {
        switch model.running {
        case .preview: return "Esikatselee"
        case .scan: return "Skannaa"
        case .connection: return "Testaa yhteyttä"
        case nil:
            if model.lastFailed { return "Virhe" }
            return model.discovered.isEmpty ? "Ei löytynyt verkosta" : "Valmis"
        }
    }

    private var color: Color {
        if model.running != nil { return .orange }
        if model.lastFailed { return .red }
        return model.discovered.isEmpty ? .secondary : .green
    }
}

/// The settings that seldom change: the preview, the files and the scanner.
struct SettingsPopover: View {
    @ObservedObject var model: ScanModel

    var body: some View {
        Form {
            Section("Skannaus") {
                Picker("Esikatselun tarkkuus", selection: $model.previewDpi) {
                    ForEach([75, 100, 150], id: \.self) { Text("\($0) dpi").tag($0) }
                }
                // Three fixed crops. The found boxes fit to the new crop at once, and Undo takes the change back.
                Picker("Kuvien tunnistus", selection: Binding(
                    get: { CropMargin.nearest(model.cropMargin) },
                    set: { value in model.undoable("Muuta rajausta") { model.cropMargin = value } })) {
                    ForEach(CropMargin.choices, id: \.value) { Text($0.label).tag($0.value) }
                }
                // A line under the menu tells what the chosen crop does.
                Text(CropMargin.choices.first { $0.value == CropMargin.nearest(model.cropMargin) }!.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Tallennus") {
                // One row for each place. A switch turns the place on or off, and the control beside it chooses the folder or the album.
                // One of the two places stays on.
                LabeledContent("Kansioon") {
                    HStack {
                        Button {
                            model.chooseFolder()
                        } label: {
                            Text(model.folder.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .help("\(model.folder.path). Valitse toinen kansio napsauttamalla.")
                        .disabled(!model.destination.keepsFiles)
                        placeSwitch(folder: true)
                    }
                }
                LabeledContent("Kuviin") {
                    HStack {
                        albumMenu
                            .disabled(!model.destination.addsToPhotos)
                        placeSwitch(folder: false)
                    }
                }
                if model.destination.addsToPhotos, let albums = model.albums,
                   !model.album.isEmpty, !albums.contains(model.album) {
                    HStack {
                        Label("Albumia ei ole kuvakirjastossa.", systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                            .font(.caption)
                        Spacer()
                        Button("Luo albumi") { model.createAlbum(named: model.album) }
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
            }
        }
        .formStyle(.grouped)
        .frame(width: 360)
        .fixedSize(horizontal: false, vertical: true)
        // The popover hangs on the gear button and would take its larger icon font.
        .font(.body)
        // The first text field takes the focus and selects its text. Start with no field in focus.
        // The popover has its own window, and it need not be the key window yet.
        .onAppear {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                for window in NSApp.windows where window.firstResponder is NSText {
                    window.makeFirstResponder(nil)
                }
            }
            if model.destination.addsToPhotos { model.loadAlbums() }
        }
    }

    /// The album of the system Photos library. PhotoKit sees only the system library, not another library that is open in Photos.
    /// The app looks for the album by its name, so the row tells when the album is not in the library and offers to make it.
    /// The switch of one place. The last place that is on cannot turn off.
    private func placeSwitch(folder: Bool) -> some View {
        let destination = model.destination
        let on = folder ? destination.keepsFiles : destination.addsToPhotos
        let other = folder ? destination.addsToPhotos : destination.keepsFiles
        return Toggle(folder ? "Kansioon" : "Kuviin", isOn: Binding(
            get: { on },
            set: { value in
                let files = folder ? value : destination.keepsFiles
                let photos = folder ? destination.addsToPhotos : value
                model.destination = files && photos ? .both : photos ? .photos : .folder
            }))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(on && !other)
    }

    /// The album menu. The last item makes a new album.
    @ViewBuilder private var albumMenu: some View {
        if let albums = model.albums {
            let missing = !model.album.isEmpty && !albums.contains(model.album)
            Picker("Albumi", selection: Binding(
                get: { model.album },
                set: { value in
                    if value == Self.newAlbumTag {
                        if let title = askAlbumName() { model.createAlbum(named: title) }
                    } else {
                        model.album = value
                    }
                })) {
                Text("Ei albumia").tag("")
                if missing { Text("\(model.album) (puuttuu)").tag(model.album) }
                Divider()
                ForEach(albums, id: \.self) { Text($0).tag($0) }
                Divider()
                Text("Uusi albumi…").tag(Self.newAlbumTag)
            }
            .labelsHidden()
            .fixedSize()
        } else {
            Text("Ei lupaa lukea kirjastoa").foregroundStyle(.secondary)
        }
    }

    /// The tag of the menu item that makes a new album. No album has this name.
    private static let newAlbumTag = "\u{1}new"

    /// Asks the name of a new album. Gives nil when the user cancels.
    private func askAlbumName() -> String? {
        let alert = NSAlert()
        alert.messageText = "Uusi albumi"
        alert.informativeText = "Albumi tulee järjestelmän kuvakirjastoon."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = "Skanneri"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        alert.addButton(withTitle: "Luo")
        alert.addButton(withTitle: "Kumoa")
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}

/// The progress of a step while the scanner works on it, then the result of the step.
struct StepStatus: View {
    @ObservedObject var model: ScanModel
    let step: ScanModel.Step

    var body: some View {
        if model.running == step {
            VStack(alignment: .leading, spacing: 6) {
                if model.progress != nil {
                    TimelineView(.animation) { timeline in
                        ProgressView(value: model.shownProgress(at: timeline.date))
                    }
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

/// The right-click menu of a saved photo. A click opens the photo in one place, and this menu offers the other places.
/// The file items show only when the file is in the chosen folder. A file in the cache folder is not for the user.
struct OpenMenu: View {
    @ObservedObject var model: ScanModel
    let file: URL

    var body: some View {
        if model.isInLibrary(file) {
            Button("Avaa Kuvissa") { model.open(file) }
        }
        if model.isKeptFile(file) {
            Button("Avaa tiedosto") { model.quickLook = file }
            Button("Näytä Finderissa") { NSWorkspace.shared.activateFileViewerSelecting([file]) }
        }
    }
}

struct BoxRow: View {
    @ObservedObject var model: ScanModel
    let index: Int
    let box: CropBox
    var focus: FocusState<CropBox.ID?>.Binding
    /// The photo row below this row. Return in the caption field moves the focus there.
    let next: CropBox.ID?

    /// The width of the scan bar in a row.
    static let sliderWidth: CGFloat = 170

    var body: some View {
        let selected = model.selection == box.id
        let file = model.scanned[box.id]
        let progress = model.scanning?.ids.contains(box.id) == true ? model.scanning : nil
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                // While the scan ends, the row keeps its name. The file name would show only for a moment,
                // because the row goes away when the scan ends.
                if let file, progress == nil {
                    Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                } else if progress != nil || model.busy {
                    Text(caption.isEmpty ? "Kuva \(index + 1)" : caption)
                        .fontWeight(selected ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer()
                } else {
                    captionField
                }
                if let progress {
                    // While the scanner works, a bar takes the place of the controls.
                    // One pass reads all boxes, so each bar fills while the scan line crosses its box.
                    let bounds = box.bounds
                    TimelineView(.animation) { timeline in
                        let readTo = Double(progress.area.y) + Double(progress.area.height) * model.shownProgress(at: timeline.date)
                        ScanBar(fraction: min(1, max(0, (readTo - Double(bounds.y)) / Double(max(1, bounds.height)))))
                    }
                    .frame(width: Self.sliderWidth)
                    // The bar ends where the correction icons end, so the place of the bin stays empty.
                    .padding(.trailing, 34)
                } else {
                Group {
                    if model.showsRestore {
                        restorePicker
                            // A gap keeps the correction icons apart from the delete button.
                            .padding(.trailing, 10)
                    }
                    Button {
                        model.selection = box.id
                        model.deleteSelected()
                    } label: {
                        // The click area reaches past the icon, up to the top and the bottom of the row,
                        // so the click does not need to hit the icon itself.
                        Image(systemName: "trash")
                            .frame(width: 36, height: 38)
                            .contentShape(Rectangle())
                            .deleteHover()
                            .padding(.vertical, -7)
                            .padding(.horizontal, -6)
                    }
                    .buttonStyle(.plain)
                    .help("Poista rajaus")
                }
                .disabled(model.isLocked(box))
                .opacity(model.isLocked(box) ? 0.4 : 1)
                }
            }
        }
        // The row has the height of its controls also when the scan bar takes their place.
        .frame(minHeight: 24)
        .padding(.horizontal, Sidebar.rowInset)
        .padding(.vertical, 7)
        .contentShape(Rectangle())
        // The pointer over the row shows its box in the preview with a highlight.
        .onHover { inside in
            if inside { model.hovered = box.id } else if model.hovered == box.id { model.hovered = nil }
        }
        // The selected row has the accent colour behind it, as a selected row in a list has.
        // A grouped form ignores a row background, so the row draws its own band past its insets.
        .background {
            // While the scanner works, the rows show no hover band.
            if selected || (model.hovered == box.id && !model.busy) {
                // The row of the box under the pointer has a grey band.
                Rectangle()
                    .fill(selected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.07))
            }
        }
        .onTapGesture {
            // A click on a scanned row opens its photo in Photos or its file in Quick Look.
            // A click on the selected row clears the selection.
            if let file {
                model.open(file)
            } else {
                model.selection = selected ? nil : box.id
            }
        }
        // Quick Look can have the key window. A scanned row then must open its file at the first click too.
        .overlay {
            if let file { FirstClick { model.open(file) } }
        }
        .help(file.map { "Avaa \($0.lastPathComponent)" } ?? "")
        .contextMenu {
            if let file { OpenMenu(model: model, file: file) }
        }
    }

    private var caption: String { model.captions[box.id] ?? "" }

    /// The name of the row is a field for the caption. Without a caption the field shows the name of the photo.
    /// The field has no frame, so the row looks the same until the user writes in it.
    private var captionField: some View {
        // A text field in a form shows its title as a label at its side, so the name goes in the prompt.
        TextField("Kuvateksti", text: Binding(
            get: { model.captions[box.id] ?? "" },
            set: { model.captions[box.id] = $0 }), prompt: Text("Kuva \(index + 1)"))
            .labelsHidden()
            .textFieldStyle(.plain)
            .fontWeight(model.selection == box.id ? .semibold : .regular)
            .focused(focus, equals: box.id)
            .onSubmit { focus.wrappedValue = next }
            // The photo of the field in focus is selected, so the preview shows which photo the caption is for.
            .onChange(of: focus.wrappedValue == box.id) { _, focused in
                if focused { model.selection = box.id }
            }
            .help("Kuvateksti, esimerkiksi kuvan takapuolen teksti. Kuvat näyttää sen kuvatekstinä.")
    }

    /// The correction of faded colours for this photo. The row first shows the correction that the app found.
    /// The correction choice of the photo. The chosen icon has a grey fill, not the accent colour.
    /// A system segmented control fills the chosen segment with the accent colour, which takes too much attention in each row.
    private var restorePicker: some View {
        let chosen = model.restoreKind(for: box)
        // The fills of the segments reach the edges of the control, so the control shows no box inside a box.
        return HStack(spacing: 0) {
            ForEach(FadeRestore.Kind.allCases) { kind in
                Button {
                    model.undoable("Valitse korjaus") { model.restoreChoices[box.id] = kind }
                } label: {
                    Image(systemName: kind.symbol)
                        .font(.system(size: 12))
                        .foregroundStyle(kind == chosen ? Color.primary : Color.secondary)
                        .frame(width: 28, height: 24)
                        .background(Rectangle()
                            .fill(kind == chosen ? Color.primary.opacity(0.18) : Color.clear))
                        .contentShape(Rectangle())
                        .iconHover(cornerRadius: 0)
                }
                .buttonStyle(.plain)
                .help(kind.label)
            }
        }
        .background(Color.primary.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .help("Korjaus: \(model.restoreKind(for: box).label). Auto valitsee sen esikatselusta.")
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
        if auto { detect() }
        clearUndo()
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
        @StateObject private var hover = HoverHighlight.HoverState()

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
                .onHover { hover.hovering = $0 }
        }

        private var foreground: Color {
            if prominent { return .white }
            // A button that deletes turns red only under the pointer, like the delete button of a photo row.
            return configuration.role == .destructive && hover.hovering && isEnabled ? .red : .primary
        }

        private var fill: Color {
            let pressed = configuration.isPressed
            if prominent { return Color.accentColor.opacity(pressed ? 0.75 : 1) }
            return Color.primary.opacity(pressed ? 0.16 : 0.09)
        }
    }
}

/// A click area that takes the first click also when its window is not the key window.
/// Quick Look takes the key window when it shows a photo. A SwiftUI tap gesture then gets no first click:
/// that click only makes the main window key, and the user must click again to show the next photo.
/// The area takes only the left mouse button. A right click or a control-click goes through to the context menu.
struct FirstClick: NSViewRepresentable {
    let action: () -> Void

    func makeNSView(context: Context) -> ClickView {
        let view = ClickView()
        view.action = action
        return view
    }

    func updateNSView(_ view: ClickView, context: Context) {
        view.action = action
    }

    final class ClickView: NSView {
        var action: (() -> Void)?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func hitTest(_ point: NSPoint) -> NSView? {
            guard let event = NSApp.currentEvent,
                  [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
                  !event.modifierFlags.contains(.control) else { return nil }
            return super.hitTest(point)
        }

        // Keep the mouse-down here, so that the mouse-up comes to this view.
        override func mouseDown(with event: NSEvent) {}

        // Do the action only when the button comes up inside the area, as a button does.
        override func mouseUp(with event: NSEvent) {
            if bounds.contains(convert(event.locationInWindow, from: nil)) { action?() }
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

/// A grey fill behind a small icon button under the pointer. It shows which control of a photo row takes the click.
struct IconHover: ViewModifier {
    var cornerRadius: CGFloat = 4
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var state = HoverHighlight.HoverState()

    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .fill(Color.primary.opacity(state.hovering && isEnabled ? 0.14 : 0)))
            .onHover { state.hovering = $0 }
    }
}

/// The delete button turns red under the pointer, with no box around it. The red tells that the click deletes.
struct DeleteHover: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    @StateObject private var state = HoverHighlight.HoverState()

    func body(content: Content) -> some View {
        content
            .foregroundStyle(state.hovering && isEnabled ? AnyShapeStyle(Color.red) : AnyShapeStyle(.secondary))
            .animation(.easeOut(duration: 0.12), value: state.hovering)
            .onHover { state.hovering = $0 }
    }
}

extension View {
    func deleteHover() -> some View {
        modifier(DeleteHover())
    }

    func hoverHighlight() -> some View {
        modifier(HoverHighlight())
    }

    func iconHover(cornerRadius: CGFloat = 4) -> some View {
        modifier(IconHover(cornerRadius: cornerRadius))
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

/// The Auto and M switch. The two halves have the same width, so the switch keeps its size when the user clicks it.
/// The chosen half has a grey fill. The accent colour stays for the scan button, the main action of the side bar.
struct ModeSwitch: View {
    @Binding var auto: Bool

    var body: some View {
        // The fill of the chosen half reaches the edges of the switch, so the switch shows no box inside a box.
        HStack(spacing: 0) {
            segment("Auto", value: true)
            segment("M", value: false)
        }
        .background(Color.primary.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: PanelButtonStyle.cornerRadius, style: .continuous))
    }

    private func segment(_ title: String, value: Bool) -> some View {
        let chosen = auto == value
        return Button { auto = value } label: {
            Text(title)
                .font(.system(size: NSFont.systemFontSize(for: .large)))
                .foregroundStyle(chosen ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Rectangle().fill(chosen ? Color.primary.opacity(0.18) : Color.clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
