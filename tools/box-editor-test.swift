import CoreGraphics
import Foundation

/// Tests the box editor with drags given as view points: draw, select, move, resize, turn, and the clicks.
/// The view shows the bed at 10 bed units for each view point, without a turn. Each check prints "ok" or "FAIL".
/// Usage: tools/run.sh box-editor-test
@main
enum BoxEditorTest {
    nonisolated(unsafe) static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        if !condition { failures += 1 }
        print(condition ? "ok  " : "FAIL", name)
    }

    static func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 0.1 }

    static func main() {
        let view = BedView(frame: CGRect(x: 0, y: 0, width: Double(Bed.width) / 10, height: Double(Bed.height) / 10),
                           turns: QuarterTurns(0))
        var page = EditPage(boxes: [], selection: nil, stack: [], scanned: [], captionable: [], busy: false, hasPreview: true)
        var editor = BoxEditor()
        let start = Date()
        var time = start
        /// A drag from one view point to another, through the points between. Gives the request and the undo name.
        func drag(_ from: CGPoint, _ to: CGPoint, after seconds: Double = 1) -> (BoxEditor.Request, String) {
            time += seconds
            page.stack = page.boxes.map(\.id)
            for step in 0...4 {
                let t = Double(step) / 4
                editor.follow(to: CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t),
                              from: from, page: &page, view: view)
            }
            return editor.end(at: to, time: time, doubleClickInterval: 0.5, page: &page, view: view)
        }
        func click(_ point: CGPoint, after seconds: Double = 1) -> (BoxEditor.Request, String) {
            drag(point, point, after: seconds)
        }

        // A drag on an empty part draws a box of 2000 x 1500 bed units and selects it.
        var (request, name) = drag(CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 250))
        check(page.boxes.count == 1 && page.selection == page.boxes.first?.id, "a drag draws a box and selects it")
        check(page.boxes.first.map { $0.size == CGSize(width: 2000, height: 1500) && near($0.center, CGPoint(x: 2000, y: 1750)) } == true,
              "the drawn box covers the drag")
        check(request == .none && name == "Uusi rajaus", "a drawn box is the undo step Uusi rajaus")
        check(editor.draft == nil && editor.drag == nil, "the drag ends")
        let first = page.boxes[0].id

        // A click on an empty part draws no box and clears the selection. A second click soon after finds the photo there.
        (request, _) = click(CGPoint(x: 500, y: 800))
        check(page.boxes.count == 1 && page.selection == nil && request == .none, "a click on an empty part only clears the selection")
        (request, _) = click(CGPoint(x: 500, y: 800), after: 0.2)
        if case .findPhoto(let point) = request { check(near(point, CGPoint(x: 5000, y: 8000)), "a double click on an empty part finds the photo") } else { check(false, "a double click on an empty part finds the photo") }
        (request, _) = click(CGPoint(x: 500, y: 800), after: 0.2)
        check(request == .none, "a third click starts again")

        // A click on a box that is not selected only selects it. A drag on it does not move it.
        let before = page.boxes[0]
        (request, _) = drag(CGPoint(x: 200, y: 175), CGPoint(x: 260, y: 175))
        check(page.selection == first && page.boxes[0] == before, "a drag on a box that is not selected only selects it")

        // A drag on the selected box moves it.
        (_, name) = drag(CGPoint(x: 200, y: 175), CGPoint(x: 250, y: 185))
        check(near(page.boxes[0].center, CGPoint(x: 2500, y: 1850)) && page.boxes[0].size == before.size, "a drag moves the selected box")
        check(name == "Siirrä rajaus", "a move is the undo step Siirrä rajaus")

        // A double click in the selected box fits the box onto the photo.
        (request, _) = click(CGPoint(x: 250, y: 185))
        (request, _) = click(CGPoint(x: 250, y: 185), after: 0.3)
        if case .refit(let id, let point) = request { check(id == first && near(point, CGPoint(x: 2500, y: 1850)), "a double click in the selected box fits it") } else { check(false, "a double click in the selected box fits it") }

        // A drag on the right side moves only that side. The box keeps a smallest size.
        // The box is 2000 x 1500 at 2500, 1850: its right side is at x 350 in the view.
        (_, name) = drag(CGPoint(x: 350, y: 185), CGPoint(x: 370, y: 185))
        check(abs(page.boxes[0].size.width - 2200) < 0.01 && abs(page.boxes[0].center.x - 2600) < 0.01, "a side drag moves only the side")
        check(name == "Muuta rajausta", "a resize is the undo step Muuta rajausta")
        (_, _) = drag(CGPoint(x: 370, y: 185), CGPoint(x: 100, y: 185))
        check(abs(page.boxes[0].size.width - BoxEditor.minimumSide) < 0.01, "a side cannot pass the other side")
        (_, _) = drag(CGPoint(x: 170, y: 185), CGPoint(x: 370, y: 185))

        // A drag on a corner moves that corner. The opposite corner stays.
        let box = page.boxes[0]
        let corners = box.corners.map(view.toView)
        let far = box.corners[0]
        (_, _) = drag(corners[2], CGPoint(x: corners[2].x + 30, y: corners[2].y + 40))
        check(near(page.boxes[0].corners[0], far), "a corner drag keeps the opposite corner")

        // A drag from just outside a corner turns the box. The turn stops at the largest angle.
        let center = view.toView(page.boxes[0].center)
        let corner = view.toView(page.boxes[0].corners[1])
        let outside = CGPoint(x: corner.x + 10, y: corner.y - 10)
        check(editor.pointer(at: outside, page: page, view: view, diagonalCursors: true) != .arrow, "the pointer shows the turn outside a corner")
        let radius = hypot(outside.x - center.x, outside.y - center.y)
        let startAngle = atan2(outside.y - center.y, outside.x - center.x)
        func around(_ degrees: Double) -> CGPoint {
            let angle = startAngle + degrees * .pi / 180
            return CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle))
        }
        (_, name) = drag(outside, around(10))
        check(abs(page.boxes[0].angle - 10) < 0.11, "a drag outside a corner turns the box")
        check(name == "Käännä rajaus", "a turn is the undo step Käännä rajaus")
        (_, _) = drag(view.toView(page.boxes[0].corners[1]).applying(.init(translationX: 10, y: -10)), around(80))
        check(page.boxes[0].angle == BoxEditor.maxAngle, "the turn stops at the largest angle")
        check(page.boxes[0].edges == nil, "a changed box no longer follows the detected edges")

        // The pointers over the selected box, over its side and over a scanned photo.
        let selected = page.boxes[0]
        check(editor.pointer(at: view.toView(selected.center), page: page, view: view, diagonalCursors: true) == .openHand,
              "an open hand over the selected box")
        page.boxes[0].angle = 0
        let side = view.toView(CGPoint(x: page.boxes[0].center.x + page.boxes[0].size.width / 2, y: page.boxes[0].center.y))
        check(editor.pointer(at: side, page: page, view: view, diagonalCursors: true) == .resizeLeftRight,
              "a resize pointer over a side")
        page.scanned = [first]
        page.captionable = [first]
        check(editor.pointer(at: view.toView(page.boxes[0].center), page: page, view: view, diagonalCursors: true) == .iBeam,
              "a text pointer over a scanned photo")
        page.captionable = []
        check(editor.pointer(at: view.toView(page.boxes[0].center), page: page, view: view, diagonalCursors: true) == .arrow,
              "an arrow over a photo that went to Photos")

        // A click on a scanned photo opens its caption field. The photo does not change.
        let scanned = page.boxes[0]
        (request, _) = drag(view.toView(scanned.center), view.toView(CGPoint(x: scanned.center.x + 500, y: scanned.center.y)))
        check(request == .editCaption(first) && page.boxes[0] == scanned, "a click on a scanned photo opens its caption field")

        // While the scanner works, a drag changes nothing.
        page.scanned = []
        page.selection = first
        page.busy = true
        let still = page
        (request, _) = drag(view.toView(scanned.center), CGPoint(x: 600, y: 600))
        check(page.boxes == still.boxes && request == .none, "a drag during a scan changes nothing")

        // A turned view gives back the same bed point.
        let turned = BedView(frame: CGRect(x: 20, y: 10, width: 700, height: 509), turns: QuarterTurns(1))
        let point = CGPoint(x: 1234, y: 5678)
        check(near(turned.toBed(turned.toView(point)), point), "a turned view gives back the same bed point")

        print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
        if failures > 0 { exit(1) }
    }
}
