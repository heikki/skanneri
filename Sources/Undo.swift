import Foundation

/// Undo and redo of the crop work in the preview.
/// Each step keeps a copy of the boxes, the corrections, the selection, the scan marks and the crop margin
/// as they were before the step.
/// The Edit menu of the window gives the Undo and Redo commands with Command-Z and Shift-Command-Z.
extension ScanModel {
    struct EditState: Equatable {
        var boxes: [CropBox]
        var restoreChoices: [CropBox.ID: FadeRestore.Kind]
        var selection: CropBox.ID?
        var scanned: [CropBox.ID: URL]
        var cropMargin: Double
    }

    var editState: EditState {
        EditState(boxes: boxes, restoreChoices: restoreChoices, selection: selection, scanned: scanned, cropMargin: cropMargin)
    }

    /// Does a step that the user can undo. The step records nothing if it changes nothing.
    func undoable(_ name: String, _ step: () -> Void) {
        let before = editState
        step()
        recordUndo(from: before, name: name)
    }

    /// Records a step that is complete, from the state before it. A drag calls this at its end.
    func recordUndo(from before: EditState, name: String) {
        guard before != editState, let undoManager else { return }
        undoManager.registerUndo(withTarget: self) { model in
            model.restore(before, name: name)
        }
        undoManager.setActionName(name)
    }

    /// Puts back an earlier state. The undo manager records the present state for the redo.
    private func restore(_ state: EditState, name: String) {
        let now = editState
        // The crop margin goes first, because a change of the margin fits the boxes again.
        if cropMargin != state.cropMargin { cropMargin = state.cropMargin }
        boxes = state.boxes
        scanned = state.scanned
        restoreChoices = state.restoreChoices
        selection = state.selection
        undoManager?.registerUndo(withTarget: self) { model in
            model.restore(now, name: name)
        }
        undoManager?.setActionName(name)
    }

    /// Forgets all steps. A new preview and a scan call this, because an earlier state does not agree with them.
    func clearUndo() {
        undoManager?.removeAllActions()
    }
}
