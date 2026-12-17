import AppKit
import ImageIO
import UniformTypeIdentifiers

/// The images in the folder of an opened preview. The arrow keys go through them,
/// so that the user can check the detection on many pages one after the other.
extension ScanModel {
    /// Opens an image of the whole bed as the preview, for example an earlier scan.
    func openPreviewFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        loadPreview(from: url)
    }

    /// Starts a new page with an image file as its preview. A file that does not open keeps the page.
    func loadPreview(from url: URL) {
        guard !busy else { return }
        statusStep = .preview
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            status = "Kuvaa ei voinut avata."
            return
        }
        endPage()
        showPage(image, file: url)
        Task { await detectPage() }
    }

    /// The image files of a folder, in the order of the Finder.
    static func imageFiles(in folder: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return files
            .filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) ?? false }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Opens the image before (-1) or after (+1) the preview file in its folder.
    /// Returns false when the preview has no file. At the first or last image, the app beeps.
    @discardableResult
    func openNeighbourFile(_ step: Int) -> Bool {
        guard let file = previewFile, !busy else { return false }
        let name = file.lastPathComponent
        let files = Self.imageFiles(in: file.deletingLastPathComponent())
        // Compare the names, so that the step works also when the user deleted or renamed the open file.
        let next = step > 0
            ? files.first { $0.lastPathComponent.localizedStandardCompare(name) == .orderedDescending }
            : files.last { $0.lastPathComponent.localizedStandardCompare(name) == .orderedAscending }
        guard let next else {
            NSSound.beep()
            return true
        }
        loadPreview(from: next)
        return true
    }

    /// Puts the name of the preview file on the pasteboard, for example to tell which page has a detection error.
    func copyPreviewFileName() {
        guard let name = previewFile?.lastPathComponent else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(name, forType: .string)
    }

    /// The name of the file and its place in the folder, for example "page8-150dpi.jpg (3/12)".
    func folderPosition(of file: URL) -> String {
        let files = Self.imageFiles(in: file.deletingLastPathComponent()).map(\.lastPathComponent)
        guard let index = files.firstIndex(of: file.lastPathComponent) else { return file.lastPathComponent }
        return "\(file.lastPathComponent) (\(index + 1)/\(files.count))"
    }

    /// Starts to read the left and right arrow keys without modifiers. The keys go to the folder only
    /// when the preview has a file and no text field has the keyboard. The canvas does not need the focus.
    func installFolderKeys() {
        guard folderKeyMonitor == nil else { return }
        folderKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.keyCode == 123 || event.keyCode == 124 else { return event }
            // The arrow keys always have the function and numeric pad flags. Option turns the selected box.
            let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
            // The keys stay with the settings popover, a sheet and a text field.
            guard modifiers.isEmpty, self.previewFile != nil, !self.settingsOpen,
                  let window = event.window, window.isKeyWindow, window.isMainWindow, window.attachedSheet == nil,
                  !(window.firstResponder is NSText) else { return event }
            return self.openNeighbourFile(event.keyCode == 124 ? 1 : -1) ? nil : event
        }
    }
}
