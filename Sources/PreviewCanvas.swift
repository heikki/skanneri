import SwiftUI

/// Shows the preview and lets the user draw, move, resize and select the crop boxes.
struct PreviewCanvas: View {
    @ObservedObject var model: ScanModel
    @StateObject private var gesture = GestureState()
    @StateObject private var zoom = ZoomState()

    private var drag: DragKind? {
        get { gesture.drag }
        nonmutating set { gesture.drag = newValue }
    }

    /// The drag in progress. It lives in an object because the build has no SwiftUI macro plugin for @State.
    final class GestureState: ObservableObject {
        var drag: DragKind?
        /// The time and the view point of the last click on an empty part of the preview or in a box.
        var lastClick: (time: Date, location: CGPoint)?
    }

    /// The zoom of the preview. A scale of 1 fits the whole bed in the view.
    /// The offset moves the zoomed bed in the view, in view points.
    final class ZoomState: ObservableObject {
        @Published var scale: CGFloat = 1
        @Published var offset: CGSize = .zero
        /// The scale when a pinch started.
        var pinchStart: CGFloat?
        /// The size of the view and the place of the pointer, for the scroll wheel.
        var viewSize: CGSize = .zero
        var pointer: CGPoint?
        var monitor: Any?

        static let range: ClosedRange<CGFloat> = 1...8

        /// The frame of the bed in the view at this zoom.
        func frame(fitted: CGRect) -> CGRect {
            let width = fitted.width * scale, height = fitted.height * scale
            return CGRect(x: fitted.midX - width / 2 + offset.width, y: fitted.midY - height / 2 + offset.height,
                          width: width, height: height)
        }

        /// Sets a new scale and keeps the bed point under the anchor in place.
        func zoom(to newScale: CGFloat, at anchor: CGPoint, fitted: CGRect) {
            let old = frame(fitted: fitted)
            let target = min(max(newScale, Self.range.lowerBound), Self.range.upperBound)
            let ratio = target / scale
            let originX = anchor.x - (anchor.x - old.minX) * ratio
            let originY = anchor.y - (anchor.y - old.minY) * ratio
            scale = target
            offset = CGSize(width: originX + fitted.width * target / 2 - fitted.midX,
                            height: originY + fitted.height * target / 2 - fitted.midY)
            clamp(fitted: fitted)
        }

        /// Moves the zoomed bed. The bed cannot leave the view.
        func pan(by delta: CGSize, fitted: CGRect) {
            offset = CGSize(width: offset.width + delta.width, height: offset.height + delta.height)
            clamp(fitted: fitted)
        }

        func reset() {
            scale = 1
            offset = .zero
        }

        private func clamp(fitted: CGRect) {
            let limitX = max(0, (fitted.width * scale - viewSize.width) / 2 + 12)
            let limitY = max(0, (fitted.height * scale - viewSize.height) / 2 + 12)
            offset = CGSize(width: min(max(offset.width, -limitX), limitX), height: min(max(offset.height, -limitY), limitY))
            if scale == 1 { offset = .zero }
        }
    }

    enum DragKind {
        /// A click on a locked box, or any click while a scan runs. It changes nothing.
        case ignore
        case create(start: CGPoint)
        case move(id: CropBox.ID, original: CropBox, start: CGPoint)
        case resize(id: CropBox.ID, original: CropBox, fixedCorner: CGPoint)
        /// A drag on one side moves only that side. The edge index counts top, right, bottom, left.
        case resizeSide(id: CropBox.ID, original: CropBox, edge: Int)
        /// A drag of the turn handle turns the box about its center.
        /// The start is the direction from the center to the pointer, in degrees, clockwise on the bed.
        case rotate(id: CropBox.ID, original: CropBox, start: Double)
    }

    private let handleSize: CGFloat = 10
    /// The distance of the turn handle inside the top side of the selected box, in view points.
    private let turnHandleDistance: CGFloat = 22
    /// The largest tilt of a box, in degrees, either way.
    static let maxAngle: Double = 45
    /// How near to a side, in view points, a drag takes that side.
    private let sideReach: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            let fitted = fit(in: geometry.size)
            let frame = zoom.frame(fitted: fitted)
            // While the scanner works, each frame draws the read line where the smoother has it.
            TimelineView(.animation(paused: model.running != .preview && model.running != .scan)) { timeline in
            let shown = model.shownProgress(at: timeline.date)
            ZStack(alignment: .topLeading) {
                Color(nsColor: .underPageBackgroundColor)
                if let preview = model.restoredPreview ?? model.shownPreview {
                    // A preview in progress shows down to the smooth read line. The scanner reads the unturned image from the top.
                    previewImage(preview, shownTo: model.running == .preview ? shown : 1, frame: frame)
                    if let progress = model.scanning {
                        // During a scan the part of each box that the scanner did not read yet is out of focus.
                        // The photo comes into focus behind the scan line. The page around the boxes stays sharp.
                        let unread = scannedBoxes(progress, frame: frame)
                            .subtracting(readPart(progress, shown: shown, frame: frame))
                        previewImage(preview, shownTo: 1, frame: frame)
                            .blur(radius: Self.scanBlur)
                            .mask { unread.fill() }
                            .transition(.opacity)
                    }
                } else {
                    Rectangle()
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.4))
                        .frame(width: frame.width, height: frame.height)
                        .offset(x: frame.minX, y: frame.minY)
                }
                if model.running == .preview, model.preview != nil {
                    // A preview in progress has the same bright line as a scan, across the whole bed at the edge of the image.
                    let line = linePath(at: Double(Bed.height) * shown, frame: frame)
                    glowingLine(line)
                }
                if let progress = model.scanning {
                    let readTo = Double(progress.area.y) + Double(progress.area.height) * shown
                    let boxes = scannedBoxes(progress, frame: frame)
                    let line = linePath(at: readTo, frame: frame).lineIntersection(boxes)
                    ZStack {
                        // A light shade on the page and a drop shadow lift the photos from the page.
                        // The shade and the shadow show only outside the boxes.
                        let page = Path(frame).subtracting(boxes)
                        page.fill(Color.black.opacity(0.1))
                        boxes.offsetBy(dx: 2, dy: 2)
                            .fill(Color.black.opacity(0.25))
                            .blur(radius: 3)
                            .mask { page.fill() }
                        // A bright white line in the boxes shows where the scanner reads now.
                        glowingLine(line)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
                // During a scan the boxes have no frames. After the scan, only the boxes without a file get their frames back.
                if model.scanning == nil {
                    ForEach(Array(model.boxes.enumerated()), id: \.element.id) { index, box in
                        if model.scanned[box.id] == nil {
                            boxView(box, number: index + 1, frame: frame)
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(.easeInOut(duration: 0.8), value: model.scanning == nil)
            }
            .contentShape(Rectangle())
            .clipped()
            .gesture(dragGesture(frame: frame))
            // A pinch on the trackpad zooms about the place of the pinch.
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        let start = zoom.pinchStart ?? zoom.scale
                        zoom.pinchStart = start
                        zoom.zoom(to: start * value.magnification, at: value.startLocation, fitted: fitted)
                    }
                    .onEnded { _ in zoom.pinchStart = nil })
            .onAppear { zoom.viewSize = geometry.size }
            .onChange(of: geometry.size) { _, size in
                zoom.viewSize = size
                zoom.reset()
            }
            .onAppear { installScrollMonitor(fitted: { fit(in: zoom.viewSize) }) }
            .onDisappear {
                if let monitor = zoom.monitor { NSEvent.removeMonitor(monitor) }
                zoom.monitor = nil
            }
            // A new preview starts with the whole bed in view.
            .onChange(of: model.preview == nil) { _, _ in zoom.reset() }
            // Over a side that a drag can move, the pointer shows the direction of the move.
            .onContinuousHover { phase in
                if case .active(let location) = phase { zoom.pointer = location } else { zoom.pointer = nil }
                // Over a corner handle of the selected box, the pointer shows a diagonal arrow.
                if case .active(let location) = phase, drag == nil, !model.busy,
                   let index = model.selectedIndex, !model.isLocked(model.boxes[index]) {
                    let handle = turnHandle(model.boxes[index], frame: frame).1
                    if hypot(handle.x - location.x, handle.y - location.y) <= handleSize {
                        NSCursor.openHand.set()
                        return
                    }
                    if isTurnZone(location, box: model.boxes[index], frame: frame) {
                        Self.turnCursor.set()
                        return
                    }
                }
                if case .active(let location) = phase, drag == nil, !model.busy,
                   let cursor = cornerCursor(at: location, frame: frame) {
                    cursor.set()
                    return
                }
                guard case .active(let location) = phase, drag == nil, !model.busy,
                      let (box, edge) = side(at: location, frame: frame) else {
                    NSCursor.arrow.set()
                    return
                }
                let points = box.corners.map { toView($0, frame: frame) }
                let a = points[edge]
                let b = points[(edge + 1) % 4]
                (abs(b.x - a.x) > abs(b.y - a.y) ? NSCursor.resizeUpDown : NSCursor.resizeLeftRight).set()
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onDeleteCommand { model.deleteSelected() }
        // Command and plus or minus zoom about the middle of the view. Command and 0 shows the whole bed.
        .onKeyPress(characters: ["+", "=", "-", "0"]) { press in
            guard press.modifiers.contains(.command) else { return .ignored }
            let fitted = fit(in: zoom.viewSize)
            let middle = CGPoint(x: zoom.viewSize.width / 2, y: zoom.viewSize.height / 2)
            switch press.characters {
            case "0": zoom.reset()
            case "-": zoom.zoom(to: zoom.scale / 1.25, at: middle, fitted: fitted)
            default: zoom.zoom(to: zoom.scale * 1.25, at: middle, fitted: fitted)
            }
            return .handled
        }
        // Option and an arrow key turn the selected box by 0.1 degrees. With Shift too, by 1 degree.
        .onKeyPress(keys: [.leftArrow, .rightArrow]) { press in
            guard press.modifiers.contains(.option) else { return .ignored }
            let step = press.modifiers.contains(.shift) ? 1.0 : 0.1
            return model.turnSelected(by: press.key == .rightArrow ? step : -step) ? .handled : .ignored
        }
    }

    @ViewBuilder
    private func boxView(_ box: CropBox, number: Int, frame: CGRect) -> some View {
        let selected = box.id == model.selection
        let file = model.scanned[box.id]
        let color = file != nil ? Color.green : selected ? Color.accentColor : Color.orange
        let points = box.corners.map { toView($0, frame: frame) }
        let outline = self.outline(box, frame: frame)
        outline.fill(color.opacity(file != nil ? 0.12 : selected ? 0.15 : 0.06))
        outline.stroke(color, lineWidth: selected ? 2 : 1.5)
        Text(file.map { $0.deletingPathExtension().lastPathComponent } ?? "\(number)")
            .font(.caption.bold())
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(color, in: Capsule())
            .foregroundStyle(.white)
            .position(toView(box.center, frame: frame))
        if selected && !model.isLocked(box) {
            // The turn handle sits on a short stem above the middle of the top side of the photo.
            let (stemStart, handle) = turnHandle(box, frame: frame)
            Path { path in
                path.move(to: stemStart)
                path.addLine(to: handle)
            }
            .stroke(Color.accentColor, lineWidth: 1.5)
            Circle()
                .fill(Color.white)
                .overlay(Circle().stroke(Color.accentColor, lineWidth: 1.5))
                .frame(width: handleSize + 2, height: handleSize + 2)
                .position(handle)
                .help("Käännä vetämällä. Hienosäätö: Optio ja nuoli vasemmalle tai oikealle.")
            ForEach(0..<4, id: \.self) { corner in
                Rectangle()
                    .fill(Color.white)
                    .overlay(Rectangle().stroke(Color.accentColor, lineWidth: 1.5))
                    .frame(width: handleSize, height: handleSize)
                    .position(points[corner])
            }
        }
    }

    /// The preview, laid out unturned, then turned about its center into the frame.
    /// The image shows from the top down to a part of its height.
    private func previewImage(_ preview: CGImage, shownTo part: Double, frame: CGRect) -> some View {
        let swaps = model.turns.swapsAxes
        let size = CGSize(width: swaps ? frame.height : frame.width, height: swaps ? frame.width : frame.height)
        return Image(decorative: preview, scale: 1)
            .resizable()
            .interpolation(.high)
            .frame(width: size.width, height: size.height)
            .mask(alignment: .top) {
                Rectangle().frame(height: size.height * part)
            }
            .rotationEffect(.degrees(model.turns.degrees))
            .position(x: frame.midX, y: frame.midY)
    }

    /// The boxes of a scan, as one path in the view.
    private func scannedBoxes(_ progress: ScanModel.ScanProgress, frame: CGRect) -> Path {
        model.boxes.filter { progress.ids.contains($0.id) }
            .reduce(Path()) { $0.union(outline($1, frame: frame)) }
    }

    /// The part of the boxes of a scan that the scanner read, as a path in the view.
    private func readPart(_ progress: ScanModel.ScanProgress, shown: Double, frame: CGRect) -> Path {
        let readTo = Double(progress.area.y) + Double(progress.area.height) * shown
        return bandPath(top: Double(progress.area.y), bottom: readTo, frame: frame)
            .intersection(scannedBoxes(progress, frame: frame))
    }

    /// A band across the whole bed from one bed row to another, as a path in the view.
    /// A band of zero height is a line.
    private func outline(_ box: CropBox, frame: CGRect) -> Path {
        Path { path in
            path.addLines(box.corners.map { toView($0, frame: frame) })
            path.closeSubpath()
        }
    }

    /// The blur radius of the part of the boxes that the scanner did not read yet, in view points.
    static let scanBlur: CGFloat = 2

    /// The bright white line that shows where the scanner reads.
    /// A sharp core sits in a wide glow. The glow grows with the width of the line.
    /// The line adds light to the image below it, so it stays bright on light and dark photos.
    private func glowingLine(_ path: Path, width: Double = 4) -> some View {
        ZStack {
            path.stroke(Color.white.opacity(0.6), lineWidth: width * 6).blur(radius: width * 4)
            path.stroke(Color.white.opacity(0.9), lineWidth: width * 2).blur(radius: width)
            path.stroke(Color.white, lineWidth: width * 0.6)
        }
        .compositingGroup()
        .blendMode(.plusLighter)
        .allowsHitTesting(false)
    }

    /// A line across the bed at a height in bed units.
    private func linePath(at y: Double, frame: CGRect) -> Path {
        Path { path in
            path.move(to: toView(CGPoint(x: 0, y: y), frame: frame))
            path.addLine(to: toView(CGPoint(x: Double(Bed.width), y: y), frame: frame))
        }
    }

    private func bandPath(top: Double, bottom: Double, frame: CGRect) -> Path {
        let corners = [CGPoint(x: 0, y: top), CGPoint(x: Double(Bed.width), y: top),
                       CGPoint(x: Double(Bed.width), y: bottom), CGPoint(x: 0, y: bottom)]
            .map { toView($0, frame: frame) }
        return Path { path in
            path.addLines(corners)
            path.closeSubpath()
        }
    }

    /// Reads the scroll wheel and the two-finger scroll over the preview.
    /// A mouse wheel, or a scroll with Command, zooms about the pointer.
    /// A two-finger scroll on a trackpad moves the zoomed preview.
    /// SwiftUI has no scroll events on macOS 14, so a local event monitor reads them.
    private func installScrollMonitor(fitted: @escaping () -> CGRect) {
        guard zoom.monitor == nil else { return }
        let zoom = zoom
        zoom.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard let pointer = zoom.pointer else { return event }
            let frame = fitted()
            if event.modifierFlags.contains(.command) || !event.hasPreciseScrollingDeltas {
                let amount = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 100 : event.scrollingDeltaY / 10
                zoom.zoom(to: zoom.scale * exp(amount), at: pointer, fitted: frame)
            } else if zoom.scale > 1 {
                zoom.pan(by: CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY), fitted: frame)
            } else {
                return event
            }
            return nil
        }
    }

    /// How far outside a corner of the selected box a drag turns the box, in view points.
    private let turnReach: CGFloat = 18

    /// True when the point is just outside a corner of the box, where a drag turns the box.
    /// The corner handle itself resizes, so the zone starts outside it.
    private func isTurnZone(_ location: CGPoint, box: CropBox, frame: CGRect) -> Bool {
        let inside = AutoCrop.contains(box, toBed(location, frame: frame))
        if inside { return false }
        return box.corners.contains { corner in
            let point = toView(corner, frame: frame)
            let distance = hypot(point.x - location.x, point.y - location.y)
            return distance > handleSize && distance <= handleSize + turnReach
        }
    }

    /// A pointer with a round arrow for the turn zones at the corners. macOS has no public turn cursor.
    static let turnCursor: NSCursor = {
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        guard let symbol = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Käännä")?
            .withSymbolConfiguration(configuration) else { return .crosshair }
        // A white copy under a black copy keeps the arrow clear on dark and light photos.
        let size = NSSize(width: symbol.size.width + 4, height: symbol.size.height + 4)
        let image = NSImage(size: size, flipped: false) { rect in
            for (color, offsets) in [(NSColor.white, [(-1.0, 0.0), (1, 0), (0, -1), (0, 1)]), (NSColor.black, [(0, 0)])] {
                let tinted = symbol.copy() as! NSImage
                tinted.lockFocus()
                color.set()
                NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop)
                tinted.unlockFocus()
                for (dx, dy) in offsets {
                    tinted.draw(in: NSRect(x: 2 + dx, y: 2 + dy, width: symbol.size.width, height: symbol.size.height))
                }
            }
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }()

    /// The start of the stem and the place of the turn handle, in the view.
    /// The handle hangs from the side of the box that is highest in the view, so it follows the turn of the view.
    private func turnHandle(_ box: CropBox, frame: CGRect) -> (CGPoint, CGPoint) {
        let points = box.corners.map { toView($0, frame: frame) }
        let center = toView(box.center, frame: frame)
        let middles = (0..<4).map { k in
            CGPoint(x: (points[k].x + points[(k + 1) % 4].x) / 2, y: (points[k].y + points[(k + 1) % 4].y) / 2)
        }
        // The handle sits inside the photo, below the middle of its top side.
        // Outside the photo, near the top of the view, the window title bar would take the clicks.
        // In a small box the handle stays above the center, where the number label is.
        let top = middles.min { $0.y < $1.y }!
        let dx = center.x - top.x, dy = center.y - top.y
        let length = max(hypot(dx, dy), 1)
        let reach = min(turnHandleDistance, length / 2)
        return (top, CGPoint(x: top.x + dx / length * reach, y: top.y + dy / length * reach))
    }

    /// The direction from the center of the box to a bed point, in degrees, clockwise on the bed.
    private func direction(from center: CGPoint, to point: CGPoint) -> Double {
        atan2(point.y - center.y, point.x - center.x) * 180 / .pi
    }

    // MARK: Geometry

    /// The frame of the turned bed in the view.
    private func fit(in size: CGSize) -> CGRect {
        let padding: CGFloat = 12
        let bed = model.turns.displaySize
        let available = CGSize(width: max(1, size.width - padding * 2), height: max(1, size.height - padding * 2))
        let scale = min(available.width / bed.width, available.height / bed.height)
        let width = bed.width * scale
        let height = bed.height * scale
        return CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
    }

    private func toView(_ point: CGPoint, frame: CGRect) -> CGPoint {
        let bed = model.turns.displaySize
        let display = model.turns.toDisplay(point)
        return CGPoint(x: frame.minX + display.x / bed.width * frame.width,
                       y: frame.minY + display.y / bed.height * frame.height)
    }

    private func toBed(_ point: CGPoint, frame: CGRect) -> CGPoint {
        let bed = model.turns.displaySize
        let display = CGPoint(x: min(max((point.x - frame.minX) / frame.width, 0), 1) * bed.width,
                              y: min(max((point.y - frame.minY) / frame.height, 0), 1) * bed.height)
        return model.turns.toBed(display)
    }

    // MARK: Gestures

    private func dragGesture(frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                // Without a preview there is nothing to crop, so a drag draws no box.
                if drag == nil {
                    drag = model.busy || model.preview == nil ? DragKind.ignore : begin(at: value.startLocation, frame: frame)
                }
                update(to: value.location, frame: frame)
            }
            .onEnded { value in
                // A click without a drag leaves a tiny box. Drop it.
                if case .create = drag, let index = model.selectedIndex,
                   model.boxes[index].size.width < 100 || model.boxes[index].size.height < 100 {
                    model.boxes.remove(at: index)
                    model.selection = nil
                    // A second click soon after the first, at the same place, finds the photo there.
                    if let last = gesture.lastClick, Date().timeIntervalSince(last.time) < NSEvent.doubleClickInterval,
                       hypot(value.location.x - last.location.x, value.location.y - last.location.y) < 5 {
                        gesture.lastClick = nil
                        model.findPhoto(at: toBed(value.location, frame: frame))
                    } else {
                        gesture.lastClick = (Date(), value.location)
                    }
                } else if case .move(let id, let original, _) = drag,
                          model.boxes.first(where: { $0.id == id })?.center == original.center {
                    // A double click in a box fits the box onto the photo under it.
                    if let last = gesture.lastClick, Date().timeIntervalSince(last.time) < NSEvent.doubleClickInterval,
                       hypot(value.location.x - last.location.x, value.location.y - last.location.y) < 5 {
                        gesture.lastClick = nil
                        model.refit(id, at: toBed(value.location, frame: frame))
                    } else {
                        gesture.lastClick = (Date(), value.location)
                    }
                } else {
                    gesture.lastClick = nil
                }
                drag = nil
            }
    }

    private func begin(at location: CGPoint, frame: CGRect) -> DragKind {
        if let index = model.selectedIndex, !model.isLocked(model.boxes[index]) {
            let box = model.boxes[index]
            let handle = turnHandle(box, frame: frame).1
            if hypot(handle.x - location.x, handle.y - location.y) <= handleSize {
                return .rotate(id: box.id, original: box, start: direction(from: box.center, to: toBed(location, frame: frame)))
            }
            let corners = box.corners
            for (corner, point) in corners.enumerated() {
                let viewPoint = toView(point, frame: frame)
                if hypot(viewPoint.x - location.x, viewPoint.y - location.y) <= handleSize {
                    return .resize(id: box.id, original: box, fixedCorner: corners[(corner + 2) % 4])
                }
            }
            if isTurnZone(location, box: box, frame: frame) {
                return .rotate(id: box.id, original: box, start: direction(from: box.center, to: toBed(location, frame: frame)))
            }
        }
        if let (box, edge) = side(at: location, frame: frame) {
            model.selection = box.id
            return .resizeSide(id: box.id, original: box, edge: edge)
        }
        let bedPoint = toBed(location, frame: frame)
        // A scanned box has no frame in the preview, so a click on it does not count.
        if let box = model.boxes.last(where: { model.scanned[$0.id] == nil && AutoCrop.contains($0, bedPoint) }) {
            model.selection = box.id
            return model.isLocked(box) ? .ignore : .move(id: box.id, original: box, start: bedPoint)
        }
        let box = CropBox(center: bedPoint, size: .zero)
        model.boxes.append(box)
        model.selection = box.id
        return .create(start: bedPoint)
    }

    private func update(to location: CGPoint, frame: CGRect) {
        let point = toBed(location, frame: frame)
        switch drag {
        case .create(let start):
            guard let index = model.selectedIndex else { return }
            model.boxes[index].center = CGPoint(x: (start.x + point.x) / 2, y: (start.y + point.y) / 2)
            model.boxes[index].size = CGSize(width: abs(point.x - start.x), height: abs(point.y - start.y))
        case .move(let id, let original, let start):
            guard let index = model.boxes.firstIndex(where: { $0.id == id }) else { return }
            model.boxes[index].center = CGPoint(x: original.center.x + point.x - start.x,
                                                y: original.center.y + point.y - start.y)
            // A box that the user changed no longer follows the detected edges.
            model.boxes[index].edges = nil
        case .resize(let id, let original, let fixed):
            guard let index = model.boxes.firstIndex(where: { $0.id == id }) else { return }
            // Measure the drag in the frame of the rotated box, from the fixed corner.
            let radians = original.angle * .pi / 180
            let dx = point.x - fixed.x
            let dy = point.y - fixed.y
            let localX = dx * cos(radians) + dy * sin(radians)
            let localY = -dx * sin(radians) + dy * cos(radians)
            model.boxes[index].size = CGSize(width: abs(localX), height: abs(localY))
            model.boxes[index].center = CGPoint(x: (fixed.x + point.x) / 2, y: (fixed.y + point.y) / 2)
            model.boxes[index].edges = nil
        case .resizeSide(let id, let original, let edge):
            guard let index = model.boxes.firstIndex(where: { $0.id == id }) else { return }
            // Work in the frame of the rotated box: x along the width, y along the height.
            let radians = original.angle * .pi / 180
            let c = cos(radians)
            let s = sin(radians)
            let dx = point.x - original.center.x
            let dy = point.y - original.center.y
            let local = CGPoint(x: dx * c + dy * s, y: -dx * s + dy * c)
            let minimum: CGFloat = 100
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
            model.boxes[index].center = CGPoint(x: original.center.x + middle.x * c - middle.y * s,
                                                y: original.center.y + middle.x * s + middle.y * c)
            model.boxes[index].size = CGSize(width: right - left, height: bottom - top)
            model.boxes[index].edges = nil
        case .rotate(let id, let original, let start):
            guard let index = model.boxes.firstIndex(where: { $0.id == id }) else { return }
            var turn = direction(from: original.center, to: point) - start
            // Keep the turn between -180 and 180 degrees, also when the pointer crosses the left side of the center.
            turn -= 360 * (turn / 360).rounded()
            let angle = original.angle + turn
            model.boxes[index].angle = min(max((angle * 10).rounded() / 10, -Self.maxAngle), Self.maxAngle)
            model.boxes[index].edges = nil
        case .ignore, nil:
            break
        }
    }

    /// The diagonal resize cursor for a corner handle of the selected box under the pointer.
    /// The cursor points along the line from the box center to the corner, as the box shows in the view.
    /// macOS 14 has no public diagonal cursor, so there the pointer stays an arrow.
    private func cornerCursor(at location: CGPoint, frame: CGRect) -> NSCursor? {
        guard #available(macOS 15, *),
              let index = model.selectedIndex, !model.isLocked(model.boxes[index]) else { return nil }
        let box = model.boxes[index]
        let center = toView(box.center, frame: frame)
        for corner in box.corners.map({ toView($0, frame: frame) })
        where hypot(corner.x - location.x, corner.y - location.y) <= handleSize {
            // The view has y down, so a corner above the center has a smaller y.
            let left = corner.x < center.x
            let top = corner.y < center.y
            let position: NSCursor.FrameResizePosition = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
            return NSCursor.frameResize(position: position, directions: .all)
        }
        return nil
    }

    /// The box and the side under the pointer. A side of a scanned or locked box does not count.
    /// The selected box comes first, then the boxes from the top of the stack.
    private func side(at location: CGPoint, frame: CGRect) -> (CropBox, Int)? {
        let open = model.boxes.filter { !model.isLocked($0) && model.scanned[$0.id] == nil }
        let ordered = open.filter { $0.id == model.selection } + open.reversed().filter { $0.id != model.selection }
        for box in ordered {
            let points = box.corners.map { toView($0, frame: frame) }
            for edge in 0..<4 where distance(from: location, to: points[edge], points[(edge + 1) % 4]) <= sideReach {
                return (box, edge)
            }
        }
        return nil
    }

    /// The distance from a point to a line segment, in view points.
    private func distance(from point: CGPoint, to a: CGPoint, _ b: CGPoint) -> CGFloat {
        let length = (b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y)
        guard length > 0 else { return hypot(point.x - a.x, point.y - a.y) }
        let t = min(max(((point.x - a.x) * (b.x - a.x) + (point.y - a.y) * (b.y - a.y)) / length, 0), 1)
        return hypot(point.x - (a.x + t * (b.x - a.x)), point.y - (a.y + t * (b.y - a.y)))
    }
}
