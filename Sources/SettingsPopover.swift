import AppKit
import SwiftUI

/// The settings that seldom change: the preview, the files and the scanner.
struct SettingsPopover: View {
    @Bindable var model: ScanModel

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
                TextField("Osoite", text: $model.host, prompt: Text(model.scanners.names.first ?? "esim. 192.168.1.20"))
                if !model.scanners.names.isEmpty {
                    Text("Löytyi verkosta: \(model.scanners.names.joined(separator: ", "))")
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

    /// The switch of one place. The last place that is on cannot turn off.
    private func placeSwitch(folder: Bool) -> some View {
        let destination = model.destination
        let on = folder ? destination.keepsFiles : destination.addsToPhotos
        let other = folder ? destination.addsToPhotos : destination.keepsFiles
        return Toggle(folder ? "Kansioon" : "Kuviin", isOn: Binding(
            get: { on },
            set: { value in
                model.destination = folder ? Destination(files: value, photos: other) : Destination(files: other, photos: value)
            }))
            .labelsHidden()
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(on && !other)
    }

    /// The album of the system Photos library. PhotoKit sees only the system library, not another library that is open in Photos.
    /// The app looks for the album by its name, so the row tells when the album is not in the library and offers to make it.
    /// The last item of the menu makes a new album.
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
}
