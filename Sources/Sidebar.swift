import AppKit
import SwiftUI

/// The side bar is the work queue from top to bottom: the settings, the preview and the detection,
/// the photos and the scan. The photos and the scan show only when there are boxes to scan.
struct Sidebar: View {
    @Bindable var model: ScanModel

    /// The inset of a row in a grouped form, and the corner radius of its box, in points.
    static let rowInset: CGFloat = 10
    static let boxCornerRadius: CGFloat = 8

    var body: some View {
        VStack(spacing: 0) {
            form
            fileRow
            Divider()
            ScannerStatus(model: model)
        }
    }

    /// A preview from a file shows the name of the file above the scanner line, with a button that copies the name.
    @ViewBuilder
    private var fileRow: some View {
        if let label = model.previewFileLabel, model.running != .preview {
            Divider()
            HStack(spacing: 8) {
                Text(label)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(model.previewFile?.path ?? label)
                Spacer(minLength: 4)
                Button { model.copyPreviewFileName() } label: { Image(systemName: "doc.on.doc") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Kopioi kuvan nimi")
                    .help("Kopioi kuvan nimi")
            }
            .font(.callout)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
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
            if !model.page.boxes.isEmpty && (!model.page.allScanned || model.running == .scan) {
                photos
            }
        }
        .formStyle(.grouped)
        .controlSize(.large)
        // A click on an empty place clears the selection. Rows and controls take their own clicks first.
        .onTapGesture { model.page.selection = nil }
    }

    // MARK: Steps

    /// The box holds only the photo rows, without a heading. The rows show how many photos there are.
    /// A box from an earlier scan has no row. A row keeps the number of its box in reading order.
    private var photos: some View {
        Section {
            // All photo rows go in one form row, so the rows have no separators and no gaps between them.
            // The band of a selected or hovered row then reaches the next row.
            let rows = Array(model.page.boxes.enumerated()).filter { model.hasRow($0.element) }
            if !rows.isEmpty {
                VStack(spacing: 0) {
                    ForEach(rows, id: \.element.id) { index, box in
                        BoxRow(model: model, index: index, box: box)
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
                    wideButton("Esikatselu") { model.scanPreview() }
                        // The next step is a preview before the first page, and after all photos of a page are scanned.
                        .buttonStyle(PanelButtonStyle(prominent: model.preview == nil
                            || (model.page.allScanned && model.running != .scan)))
                        .disabled(model.busy)
                        .help("Skannaa koko lasin nopeasti (⇧⌘P)")
                }
                Group {
                    rotateButton(by: -1, symbol: "arrow.counterclockwise", label: "Käännä vasemmalle",
                                 help: "Käännä esikatselua vasemmalle (⌘L)")
                    rotateButton(by: 1, symbol: "arrow.clockwise", label: "Käännä oikealle",
                                 help: "Käännä esikatselua oikealle (⌘R)")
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
                        .disabled(model.busy || model.page.boxes.isEmpty)
                }
            }
        }
        .buttonStyle(PanelButtonStyle())
        .padding(.top, 8)
    }

    /// A button that turns the preview by a quarter turn. -1 turns it to the left, 1 to the right.
    private func rotateButton(by quarterTurns: Int, symbol: String, label: String, help: String) -> some View {
        Button { model.rotate(by: quarterTurns) } label: {
            // The turn puts the arrow head further in the direction of the rotation.
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .rotationEffect(.degrees(Double(quarterTurns) * 45))
        }
        .accessibilityLabel(label)
        .help(help)
    }

    /// The scan button under the photo box.
    private var scanControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.running == .scan {
                wideButton("Peruuta", role: .cancel) { model.cancel() }
                    .keyboardShortcut(.cancelAction)
            } else if !model.page.allScanned {
                // The green boxes show a finished page, so it needs no text.
                let count = model.page.pendingBoxes.count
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

    /// Sends the waiting photos to Photos. Without waiting photos, the button opens Photos.
    /// A badge shows the number of waiting photos.
    private var photosButton: some View {
        let count = model.handoff.waiting.count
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
        .disabled(model.handoff.sending)
        .accessibilityLabel(count > 0 ? "Siirrä Kuviin" : "Avaa Kuvat")
        .help(count > 0 ? (count > 1 ? "Siirrä \(count) kuvaa Kuviin" : "Siirrä kuva Kuviin") : "Avaa Kuvat")
    }

    /// The settings that change from page to page sit in one row as menus.
    /// The folder button opens the folder in Finder, or the Photos app when only the Photos library keeps the photos. The gear opens the other settings in a popover.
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
                autoButton
            }
            Group {
                // Photos that wait to go to Photos turn the button into the Photos button, also when the folder keeps the photos.
                if model.destination.keepsFiles && model.handoff.waiting.isEmpty {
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

/// The progress of a step while the scanner works on it, then the result of the step.
struct StepStatus: View {
    let model: ScanModel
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

/// A line at the bottom of the side bar: the scanner and its state.
/// The state comes from Bonjour and from the last job, so the app sends nothing to the scanner for it.
struct ScannerStatus: View {
    let model: ScanModel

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
        return "Testaa yhteys: \(model.scanners.names.first ?? model.host)"
    }

    /// The Bonjour name without the serial number in brackets, or the typed address.
    private var name: String {
        if let found = model.scanners.names.first {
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
            return model.scanners.names.isEmpty ? "Ei löytynyt verkosta" : "Valmis"
        }
    }

    private var color: Color {
        if model.running != nil { return .orange }
        if model.lastFailed { return .red }
        return model.scanners.names.isEmpty ? .secondary : .green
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
