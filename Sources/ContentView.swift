import AppKit
import QuickLook
import SwiftUI

struct ContentView: View {
    @Bindable var model: ScanModel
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
