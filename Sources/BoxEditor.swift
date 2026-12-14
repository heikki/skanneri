import CoreGraphics
import Foundation

/// The place of the turned bed in the view. It changes view points to bed points and back.
struct BedView {
    /// The frame of the turned bed in the view, at the present zoom.
    var frame: CGRect
    var turns: QuarterTurns

    func toView(_ point: CGPoint) -> CGPoint {
        let bed = turns.displaySize
        let display = turns.toDisplay(point)
        return CGPoint(x: frame.minX + display.x / bed.width * frame.width,
                       y: frame.minY + display.y / bed.height * frame.height)
    }

    /// A point outside the bed goes to the nearest edge of the bed.
    func toBed(_ point: CGPoint) -> CGPoint {
        let bed = turns.displaySize
        let display = CGPoint(x: min(max((point.x - frame.minX) / frame.width, 0), 1) * bed.width,
                              y: min(max((point.y - frame.minY) / frame.height, 0), 1) * bed.height)
        return turns.toBed(display)
    }
}

/// The crop boxes of the page as the box editor sees them.
struct EditPage: Equatable {
    var boxes: [CropBox]
    var selection: CropBox.ID?
    /// The boxes from the bottom to the top. The selected box and the hovered box lie on top.
    var stack: [CropBox.ID]
    /// The boxes that have their file. They have no frame, and a click on one opens its caption field.
    var scanned: Set<CropBox.ID>
    /// The scanned boxes whose caption the user can still change.
    var captionable: Set<CropBox.ID>
    /// True while the scanner works. Then no box changes.
    var busy: Bool
    /// False before the first preview. Then there is nothing to crop.
    var hasPreview: Bool

    /// The boxes in the order of the stack.
    var stacked: [CropBox] {
        stack.compactMap { id in boxes.first { $0.id == id } }
    }

    var selectedIndex: Int? {
        boxes.firstIndex { $0.id == selection }
    }

    /// The user cannot change a box while a scan runs, or after the app scanned it.
    func isLocked(_ box: CropBox) -> Bool {
        busy || scanned.contains(box.id)
    }
}

/// The work of the mouse on the crop boxes in the preview: draw, select, move, resize and turn a box,
/// and the clicks that find a photo, fit a box or open a caption field.
/// The editor works in view points for the reach of the handles, and in bed points for the boxes.
/// It changes only the page that it gets. The preview canvas gives it the events and shows the result.
struct BoxEditor {
    enum Drag: Equatable {
        /// A click on a locked box, or any click while a scan runs. It changes nothing.
        case ignore
        case create(start: CGPoint)
        case move(id: CropBox.ID, original: CropBox, start: CGPoint)
        case resize(id: CropBox.ID, original: CropBox, fixedCorner: CGPoint)
        /// A drag on one side moves only that side. The edge index counts top, right, bottom, left.
        case resizeSide(id: CropBox.ID, original: CropBox, edge: Int)
        /// A click on a scanned photo opens its caption field.
        case caption(id: CropBox.ID)
        /// A drag from just outside a corner turns the box about its center.
        /// The start is the direction from the center to the pointer, in degrees, clockwise on the bed.
        case rotate(id: CropBox.ID, original: CropBox, start: Double)
    }

    /// The work that a click asks for at the end of a drag. The app does it, because it needs the preview.
    enum Request: Equatable {
        case none
        /// A double click on an empty part of the preview finds the photo at the bed point.
        case findPhoto(CGPoint)
        /// A double click in a box fits the box onto the photo under it.
        case refit(CropBox.ID, CGPoint)
        /// A click on a scanned photo opens its caption field.
        case editCaption(CropBox.ID)
    }

    /// The pointer that the view shows over a point.
    enum Pointer: Equatable {
        case arrow
        /// Over a box that a drag can move.
        case openHand
        /// Over a scanned photo whose caption the user can change.
        case iBeam
        /// Just outside a corner of the selected box. The angle is the direction from the center to the corner in the view, in radians.
        case turn(angle: CGFloat)
        /// Over a corner of the selected box. A drag there resizes the box.
        case corner(left: Bool, top: Bool)
        case resizeUpDown
        case resizeLeftRight
    }

    /// The largest tilt of a box, in degrees, either way.
    static let maxAngle: Double = 45
    /// How near to a corner of the selected box, in view points, a drag takes that corner.
    static let handleSize: CGFloat = 10
    /// How near to a side, in view points, a drag takes that side.
    static let sideReach: CGFloat = 5
    /// How far outside a corner of the selected box a drag turns the box, in view points.
    static let turnReach: CGFloat = 18
    /// The smallest side of a box, in bed units. A drawn box with a shorter side is the result of a click.
    static let minimumSide: CGFloat = 100

    private(set) var drag: Drag?
    /// The box that a drag draws. It goes into the page only when the user releases the button.
    private(set) var draft: CropBox?
    /// The time and the view point of the last click on an empty part of the preview or in a box.
    private var lastClick: (time: Date, location: CGPoint)?

    var isMoving: Bool {
        if case .move = drag { return true }
        return false
    }

    // MARK: Drag

    /// Follows the pointer during a drag. The first call of a drag starts it at the start point.
    mutating func follow(to location: CGPoint, from start: CGPoint, page: inout EditPage, view: BedView) {
        if drag == nil {
            // Without a preview there is nothing to crop, so a drag draws no box.
            drag = page.busy || !page.hasPreview ? .ignore : begin(at: start, page: &page, view: view)
        }
        update(to: location, page: &page, view: view)
    }

    /// Ends the drag. Gives the work that the click asks for, and the name of the step in the Undo command.
    /// A second click soon after the first, at the same place, is a double click.
    mutating func end(at location: CGPoint, time: Date, doubleClickInterval: TimeInterval,
                      page: inout EditPage, view: BedView) -> (request: Request, undoName: String) {
        func isDoubleClick() -> Bool {
            guard let last = lastClick else { return false }
            return time.timeIntervalSince(last.time) < doubleClickInterval
                && hypot(location.x - last.location.x, location.y - last.location.y) < 5
        }
        var request = Request.none
        let drawn = draft
        draft = nil
        switch drag {
        case .create:
            // At the end of a drag, the drawn box goes into the page.
            // A click without a drag, or a drag that ends with a tiny box, adds no box.
            if let drawn, !Self.isTiny(drawn) {
                page.boxes.append(drawn)
                page.selection = drawn.id
                lastClick = nil
            } else {
                page.selection = nil
                if isDoubleClick() {
                    lastClick = nil
                    request = .findPhoto(view.toBed(location))
                } else {
                    lastClick = (time, location)
                }
            }
        case .move(let id, let original, _) where page.boxes.first(where: { $0.id == id })?.center == original.center:
            // A box that did not move got a click.
            if isDoubleClick() {
                lastClick = nil
                request = .refit(id, view.toBed(location))
            } else {
                lastClick = (time, location)
            }
        case .caption(let id):
            request = .editCaption(id)
            lastClick = nil
        default:
            lastClick = nil
        }
        let name = Self.undoName(drag)
        drag = nil
        return (request, name)
    }

    /// The name of a drag in the Undo command of the Edit menu.
    static func undoName(_ drag: Drag?) -> String {
        switch drag {
        case .create: "Uusi rajaus"
        case .move: "Siirrä rajaus"
        case .rotate: "Käännä rajaus"
        default: "Muuta rajausta"
        }
    }

    private mutating func begin(at location: CGPoint, page: inout EditPage, view: BedView) -> Drag {
        if let index = page.selectedIndex, !page.isLocked(page.boxes[index]) {
            let box = page.boxes[index]
            let corners = box.corners
            for (corner, point) in corners.enumerated() {
                let viewPoint = view.toView(point)
                if hypot(viewPoint.x - location.x, viewPoint.y - location.y) <= Self.handleSize {
                    return .resize(id: box.id, original: box, fixedCorner: corners[(corner + 2) % 4])
                }
            }
            if Self.turnCorner(location, box: box, view: view) != nil {
                return .rotate(id: box.id, original: box, start: Self.direction(from: box.center, to: view.toBed(location)))
            }
        }
        if let (box, edge) = Self.side(at: location, page: page, view: view) {
            page.selection = box.id
            return .resizeSide(id: box.id, original: box, edge: edge)
        }
        let bedPoint = view.toBed(location)
        // A scanned box has no frame in the preview, so a click on it does not count.
        // A click on another box only selects it. Only the selected box moves.
        if let box = page.stacked.last(where: { !page.scanned.contains($0.id) && AutoCrop.contains($0, bedPoint) }) {
            guard box.id == page.selection else {
                page.selection = box.id
                return .ignore
            }
            return page.isLocked(box) ? .ignore : .move(id: box.id, original: box, start: bedPoint)
        }
        // A click on a scanned photo opens its caption field. A drag there does nothing.
        if let box = page.stacked.last(where: { page.scanned.contains($0.id) && AutoCrop.contains($0, bedPoint) }) {
            page.selection = nil
            return .caption(id: box.id)
        }
        // The new box goes into the page only at the end of the drag.
        page.selection = nil
        draft = CropBox(center: bedPoint, size: .zero)
        return .create(start: bedPoint)
    }

    private mutating func update(to location: CGPoint, page: inout EditPage, view: BedView) {
        let point = view.toBed(location)
        func change(_ id: CropBox.ID, _ edit: (inout CropBox) -> Void) {
            guard let index = page.boxes.firstIndex(where: { $0.id == id }) else { return }
            edit(&page.boxes[index])
            // A box that the user changed no longer follows the detected edges.
            page.boxes[index].edges = nil
        }
        switch drag {
        case .create(let start):
            draft?.center = CGPoint(x: (start.x + point.x) / 2, y: (start.y + point.y) / 2)
            draft?.size = CGSize(width: abs(point.x - start.x), height: abs(point.y - start.y))
        case .move(let id, let original, let start):
            // Add the shift as one value. Then a click without a shift keeps the center exactly, and end(at:) sees a click.
            change(id) { $0.center = CGPoint(x: original.center.x + (point.x - start.x), y: original.center.y + (point.y - start.y)) }
        case .resize(let id, let original, let fixed):
            // Measure the drag in the frame of the turned box, from the fixed corner.
            let radians = original.angle * .pi / 180
            let dx = point.x - fixed.x
            let dy = point.y - fixed.y
            let localX = dx * cos(radians) + dy * sin(radians)
            let localY = -dx * sin(radians) + dy * cos(radians)
            change(id) {
                $0.size = CGSize(width: abs(localX), height: abs(localY))
                $0.center = CGPoint(x: (fixed.x + point.x) / 2, y: (fixed.y + point.y) / 2)
            }
        case .resizeSide(let id, let original, let edge):
            // Work in the frame of the turned box: x along the width, y along the height.
            let radians = original.angle * .pi / 180
            let c = cos(radians)
            let s = sin(radians)
            let dx = point.x - original.center.x
            let dy = point.y - original.center.y
            let local = CGPoint(x: dx * c + dy * s, y: -dx * s + dy * c)
            let minimum = Self.minimumSide
            var left = -original.size.width / 2
            var right = original.size.width / 2
            var top = -original.size.height / 2
            var bottom = original.size.height / 2
            switch edge {
            case 0: top = min(local.y, bottom - minimum)
            case 1: right = max(local.x, left + minimum)
            case 2: bottom = max(local.y, top + minimum)
            default: left = min(local.x, right - minimum)
            }
            let middle = CGPoint(x: (left + right) / 2, y: (top + bottom) / 2)
            change(id) {
                $0.center = CGPoint(x: original.center.x + middle.x * c - middle.y * s,
                                    y: original.center.y + middle.x * s + middle.y * c)
                $0.size = CGSize(width: right - left, height: bottom - top)
            }
        case .rotate(let id, let original, let start):
            var turn = Self.direction(from: original.center, to: point) - start
            // Keep the turn between -180 and 180 degrees, also when the pointer crosses the left side of the center.
            turn -= 360 * (turn / 360).rounded()
            let angle = original.angle + turn
            change(id) { $0.angle = min(max((angle * 10).rounded() / 10, -Self.maxAngle), Self.maxAngle) }
        case .ignore, .caption, nil:
            break
        }
    }

    // MARK: Pointer

    /// The pointer over a point of the view when no drag runs.
    /// `diagonalCursors` is false when the system has no diagonal resize pointer. Then a corner shows no special pointer.
    func pointer(at location: CGPoint, page: EditPage, view: BedView, diagonalCursors: Bool) -> Pointer {
        guard drag == nil, !page.busy else { return .arrow }
        if let index = page.selectedIndex, !page.isLocked(page.boxes[index]) {
            let box = page.boxes[index]
            let center = view.toView(box.center)
            // Just outside a corner of the selected box, the pointer shows the turn.
            if let corner = Self.turnCorner(location, box: box, view: view) {
                return .turn(angle: atan2(corner.y - center.y, corner.x - center.x))
            }
            // Over a corner of the selected box, the pointer shows a diagonal arrow.
            if diagonalCursors {
                for corner in box.corners.map(view.toView)
                where hypot(corner.x - location.x, corner.y - location.y) <= Self.handleSize {
                    // The view has y down, so a corner above the center has a smaller y.
                    return .corner(left: corner.x < center.x, top: corner.y < center.y)
                }
            }
        }
        if let (box, edge) = Self.side(at: location, page: page, view: view) {
            // Over a side that a drag can move, the pointer shows the direction of the move.
            let points = box.corners.map(view.toView)
            let a = points[edge]
            let b = points[(edge + 1) % 4]
            return abs(b.x - a.x) > abs(b.y - a.y) ? .resizeUpDown : .resizeLeftRight
        }
        let bedPoint = view.toBed(location)
        // Over the selected box, the pointer shows an open hand, because a drag moves it.
        if let box = page.stacked.last(where: { !page.scanned.contains($0.id) && AutoCrop.contains($0, bedPoint) }),
           box.id == page.selection, !page.isLocked(box) {
            return .openHand
        }
        // Over a scanned photo, the pointer shows a text cursor, because a click there opens the caption field.
        // A photo in Photos keeps its caption, so the pointer stays an arrow there.
        if !page.boxes.contains(where: { !page.scanned.contains($0.id) && AutoCrop.contains($0, bedPoint) }),
           page.boxes.contains(where: { page.captionable.contains($0.id) && AutoCrop.contains($0, bedPoint) }) {
            return .iBeam
        }
        return .arrow
    }

    // MARK: Geometry

    /// A box below this size is the result of a click, not of a drag.
    static func isTiny(_ box: CropBox) -> Bool {
        box.size.width < minimumSide || box.size.height < minimumSide
    }

    /// The corner of the box, in the view, when the point is just outside it. A drag there turns the box.
    /// The corner handle itself resizes, so the zone starts outside it.
    static func turnCorner(_ location: CGPoint, box: CropBox, view: BedView) -> CGPoint? {
        if AutoCrop.contains(box, view.toBed(location)) { return nil }
        return box.corners.map(view.toView).first { point in
            let distance = hypot(point.x - location.x, point.y - location.y)
            return distance > handleSize && distance <= handleSize + turnReach
        }
    }

    /// The selected box and its side under the pointer. Only the selected box changes,
    /// so a drag on a side of another box does nothing. A side of a scanned or locked box does not count.
    static func side(at location: CGPoint, page: EditPage, view: BedView) -> (CropBox, Int)? {
        guard let index = page.selectedIndex else { return nil }
        let box = page.boxes[index]
        guard !page.isLocked(box) else { return nil }
        let points = box.corners.map(view.toView)
        for edge in 0..<4 where distance(from: location, to: points[edge], points[(edge + 1) % 4]) <= sideReach {
            return (box, edge)
        }
        return nil
    }

    /// The direction from the center of the box to a bed point, in degrees, clockwise on the bed.
    static func direction(from center: CGPoint, to point: CGPoint) -> Double {
        atan2(point.y - center.y, point.x - center.x) * 180 / .pi
    }

    /// The distance from a point to a line segment, in view points.
    static func distance(from point: CGPoint, to a: CGPoint, _ b: CGPoint) -> CGFloat {
        let length = (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)
        guard length > 0 else { return hypot(point.x - a.x, point.y - a.y) }
        let t = min(max(((point.x - a.x) * (b.x - a.x) + (point.y - a.y) * (b.y - a.y)) / length, 0), 1)
        return hypot(point.x - (a.x + t * (b.x - a.x)), point.y - (a.y + t * (b.y - a.y)))
    }
}
