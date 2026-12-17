import CoreGraphics
import Foundation

/// Tests the rules of a page without the app: the reading order in each turn, the locks, the rows,
/// the stack, a detection, a found photo, a refit, a turn, a delete and a new crop margin.
/// Each check prints "ok" or "FAIL".
/// Usage: tools/run.sh page-test
@main
enum PageTest {
    nonisolated(unsafe) static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        if !condition { failures += 1 }
        print(condition ? "ok  " : "FAIL", name)
    }

    static func box(_ x: Double, _ y: Double, _ width: Double = 2000, _ height: Double = 1500) -> CropBox {
        CropBox(center: CGPoint(x: x, y: y), size: CGSize(width: width, height: height))
    }

    static func main() {
        // Four photos in two rows on the bed: a and b at the top, c and d below them.
        // b sits a little lower than a, but less than half a photo, so a and b are in the same row.
        let a = box(2000, 2000), b = box(6000, 2400), c = box(2000, 6000), d = box(6000, 6000)
        let file = URL(fileURLWithPath: "/tmp/page-test.jpg")

        var page = Page()
        page.replaceBoxes(with: [d, c, b, a], turns: QuarterTurns(0))
        check(page.boxes.map(\.id) == [a, b, c, d].map(\.id), "without a turn the order is row by row, left to right")
        page.sort(turns: QuarterTurns(1))
        // A quarter turn clockwise puts the left column of the bed at the top of the view, read from right to left of the bed.
        check(page.boxes.map(\.id) == [c, a, d, b].map(\.id), "a quarter turn reads the turned rows")
        page.sort(turns: QuarterTurns(2))
        check(page.boxes.map(\.id) == [d, c, b, a].map(\.id), "a half turn reads the page backwards")
        page.sort(turns: QuarterTurns(0))

        // A detection clears the scan marks and the selection.
        page.scanned[a.id] = file
        page.selection = b.id
        page.replaceBoxes(with: [a, b, c, d], turns: QuarterTurns(0))
        check(page.scanned.isEmpty && page.selection == nil, "a detection starts a scanned page again")

        // A scanned box is locked, has no row after its scan, and counts as done.
        page.scanned[a.id] = file
        check(page.isLocked(a, busy: false) && !page.isLocked(b, busy: false), "a scanned box is locked")
        check(page.isLocked(b, busy: true), "each box is locked during a scan")
        check(!page.hasRow(a, scanning: []) && page.hasRow(a, scanning: [a.id]) && page.hasRow(b, scanning: []),
              "a scanned box keeps its row only while the scanner reads it")
        check(page.pendingBoxes.map(\.id) == [b, c, d].map(\.id) && !page.allScanned, "the other boxes wait for the scan")

        // The stack: the selected box on top, then the hovered box. A scan does not raise the hovered box.
        page.selection = c.id
        check(page.stackOrder(hovered: a.id, busy: false).map(\.id) == [b, d, a, c].map(\.id),
              "the selected box is on top and the hovered box under it")
        check(page.stackOrder(hovered: a.id, busy: true).map(\.id) == [a, b, d, c].map(\.id),
              "during a scan the hovered box stays in its place")

        // A found photo that covers a box of the page does not go in. Another one goes in and is selected.
        let copy = box(2050, 2020)
        check(!page.addFound(copy, turns: QuarterTurns(0)) && page.boxes.count == 4, "a found photo on a box does not go in")
        let e = box(2000, 10000)
        check(page.addFound(e, turns: QuarterTurns(0)) && page.selection == e.id && page.boxes.last?.id == e.id,
              "a new found photo goes in, in reading order, and is selected")

        // A refit applies only to the rough box that the search started from.
        var moved = e
        moved.center.x += 100
        let fitted = box(2010, 10010)
        check(!page.replace(moved, with: fitted), "a refit of a box that the user moved does not apply")
        check(page.replace(e, with: fitted) && page.boxes.contains { $0.center == fitted.center }, "a refit replaces the rough box")

        // A turn stops at the limit of the box editor and forgets the detected edges. A locked box does not turn.
        page.selection = c.id
        page.boxes[2].edges = DetectedEdges(angle: 0, paperCenter: c.center, paperSize: c.size,
                                            pictureCenter: c.center, pictureSize: c.size)
        check(page.turnSelected(by: 60, busy: false) && page.boxes[2].angle == BoxEditor.maxAngle && page.boxes[2].edges == nil,
              "a turn stops at the limit and forgets the edges")
        page.selection = a.id
        check(!page.turnSelected(by: 1, busy: false), "a scanned box does not turn")
        page.deleteSelected(busy: false)
        check(page.boxes.contains { $0.id == a.id }, "a scanned box is not deleted")
        page.selection = d.id
        page.deleteSelected(busy: true)
        check(page.boxes.contains { $0.id == d.id }, "no box is deleted during a scan")
        page.deleteSelected(busy: false)
        check(!page.boxes.contains { $0.id == d.id } && page.selection == nil, "the selected box is deleted")

        // A new crop margin fits the detected boxes again, but not a scanned box.
        let edges = DetectedEdges(angle: 0, paperCenter: CGPoint(x: 5000, y: 5000), paperSize: CGSize(width: 3000, height: 2000),
                                  pictureCenter: CGPoint(x: 5000, y: 5000), pictureSize: CGSize(width: 2600, height: 1600))
        var detected = box(5000, 5000, 3000, 2000)
        detected.edges = edges
        var scannedBox = detected
        scannedBox.id = UUID()
        var margins = Page()
        margins.boxes = [detected, scannedBox]
        margins.scanned[scannedBox.id] = file
        margins.fit(margin: 0)
        check(margins.boxes[0].size == edges.pictureSize && margins.boxes[1].size == edges.paperSize,
              "a new margin fits the detected box and keeps the scanned box")

        print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
        if failures > 0 { exit(1) }
    }
}
