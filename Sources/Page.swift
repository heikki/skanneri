import CoreGraphics
import Foundation

/// The crop work on one page: the boxes, the selection, the scan marks and the corrections that the user chose.
/// It has no AppKit, no scanner and no settings, so a tool can test its rules. ScanModel keeps one page.
struct Page: Equatable {
    var boxes: [CropBox] = []
    /// The selected box lies on top. The preview shows its correction where it covers other boxes.
    var selection: CropBox.ID?
    /// The file of each box that the app scanned. A scanned box is locked.
    var scanned: [CropBox.ID: URL] = [:]
    /// The correction that the user chose in a photo row. A box without a choice gets the found correction.
    var restoreChoices: [CropBox.ID: FadeRestore.Kind] = [:]

    var selectedIndex: Int? {
        boxes.firstIndex { $0.id == selection }
    }

    /// The boxes that have no file yet. The next scan reads them.
    var pendingBoxes: [CropBox] {
        boxes.filter { scanned[$0.id] == nil }
    }

    /// True when each box has its file. Then only a new preview starts again.
    var allScanned: Bool {
        !boxes.isEmpty && pendingBoxes.isEmpty
    }

    /// The user cannot change a box while a scan runs, or after the app scanned it.
    func isLocked(_ box: CropBox, busy: Bool) -> Bool {
        busy || scanned[box.id] != nil
    }

    /// True when the box has a row in the side bar: it waits for a scan, or the scanner reads it now.
    func hasRow(_ box: CropBox, scanning: Set<CropBox.ID>) -> Bool {
        scanned[box.id] == nil || scanning.contains(box.id)
    }

    /// The boxes from the bottom to the top. A later box lies on an earlier box.
    /// The hovered box lies on top of these, and the selected box on top of all. During a scan, no box is raised by the pointer.
    func stackOrder(hovered: CropBox.ID?, busy: Bool) -> [CropBox] {
        let raised = busy ? nil : hovered
        func rank(_ box: CropBox) -> Int { box.id == selection ? 2 : box.id == raised ? 1 : 0 }
        return boxes.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element)
    }

    /// Numbers the boxes in reading order, as the user sees them.
    /// Two boxes are in the same row if their centers are less than half a box height apart.
    mutating func sort(turns: QuarterTurns) {
        func height(_ box: CropBox) -> Double {
            turns.swapsAxes ? box.size.width : box.size.height
        }
        boxes.sort { a, b in
            let pa = turns.toDisplay(a.center)
            let pb = turns.toDisplay(b.center)
            if abs(pa.y - pb.y) < min(height(a), height(b)) / 2 {
                return pa.x < pb.x
            }
            return pa.y < pb.y
        }
    }

    /// Puts the boxes of a detection in place of all boxes. The detection starts a scanned page again,
    /// so the scan marks go. The caller saves the open caption first.
    mutating func replaceBoxes(with found: [CropBox], turns: QuarterTurns) {
        scanned = [:]
        boxes = found
        sort(turns: turns)
        selection = nil
    }

    /// True when a box covers the same photo as a box of the page.
    func overlaps(_ box: CropBox) -> Bool {
        boxes.contains {
            AutoCrop.insideShare(of: $0, in: box) > AutoCrop.maximumOverlap
                || AutoCrop.insideShare(of: box, in: $0) > AutoCrop.maximumOverlap
        }
    }

    /// Adds a box that a search found and selects it. Gives false, and adds nothing, when a box of the page
    /// covers the same photo. The user can add such a box during the search.
    @discardableResult
    mutating func addFound(_ box: CropBox, turns: QuarterTurns) -> Bool {
        guard !overlaps(box) else { return false }
        boxes.append(box)
        sort(turns: turns)
        selection = box.id
        return true
    }

    /// Puts a fitted box in place of the rough box that the search started from.
    /// Gives false when the user moved or removed the rough box during the search.
    @discardableResult
    mutating func replace(_ rough: CropBox, with box: CropBox) -> Bool {
        guard let index = boxes.firstIndex(where: { $0.id == rough.id }), boxes[index] == rough else { return false }
        boxes[index] = box
        return true
    }

    /// Turns the selected box by a number of degrees, up to the limit of the box editor.
    /// Gives false when no box can turn.
    @discardableResult
    mutating func turnSelected(by degrees: Double, busy: Bool) -> Bool {
        guard let index = selectedIndex, !isLocked(boxes[index], busy: busy) else { return false }
        let angle = ((boxes[index].angle + degrees) * 10).rounded() / 10
        boxes[index].angle = min(max(angle, -BoxEditor.maxAngle), BoxEditor.maxAngle)
        // A turned box no longer agrees with the detected edges.
        boxes[index].edges = nil
        return true
    }

    /// Removes the selected box. A locked box stays.
    mutating func deleteSelected(busy: Bool) {
        guard let index = selectedIndex, !isLocked(boxes[index], busy: busy) else { return }
        boxes.remove(at: index)
        selection = nil
    }

    /// Fits each detected box again at a new crop margin. A scanned box keeps its crop.
    mutating func fit(margin: Double) {
        for index in boxes.indices where scanned[boxes[index].id] == nil {
            boxes[index] = boxes[index].fitted(margin)
        }
    }

    /// Takes the boxes and the selection from the box editor. A part that did not change stays as it is.
    mutating func apply(_ edit: EditPage) {
        if boxes != edit.boxes { boxes = edit.boxes }
        if selection != edit.selection { selection = edit.selection }
    }
}
