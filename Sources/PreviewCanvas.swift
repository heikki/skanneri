import SwiftUI

/// Shows the preview and lets the user draw, move, resize and select the crop boxes.
struct PreviewCanvas: View {
    @Bindable var model: ScanModel
    @State private var gesture = GestureState()
    @State private var zoom = ZoomState()
    @FocusState private var captionFocused: Bool

    /// The drag in progress.
    @Observable final class GestureState {
        /// The editor of the boxes. It keeps the drag and the box that a drag draws.
        var editor = BoxEditor()
        /// The state before the drag, for the undo of the drag.
        @ObservationIgnored var before: ScanModel.EditState?
    }

    var body: some View {
        GeometryReader { geometry in
            let fitted = fit(in: geometry.size)
            let frame = zoom.frame(fitted: fitted)
            // While the scanner works, each frame draws the read line where the smoother has it.
            TimelineView(.animation(paused: model.running != .preview && model.running != .scan)) { timeline in
                let shown = model.shownProgress(at: timeline.date)
                ZStack(alignment: .topLeading) {
                    Color(nsColor: .underPageBackgroundColor)
                    previewLayers(shown: shown, frame: frame)
                    readLine(shown: shown, frame: frame)
                    // During a scan the boxes have no frames. After the scan, only the boxes without a file get their frames back.
                    if model.scanning == nil {
                        boxFrames(frame: frame)
                    }
                    // After the scan, the user writes the text from the back of each photo on the photo.
                    if model.scanning == nil {
                        ForEach(model.page.boxes.filter { model.page.scanned[$0.id] != nil }) { box in
                            captionView(box, frame: frame)
                        }
                    }
                    // The box that a drag draws has the frame of the selected box.
                    if let draft = gesture.editor.draft {
                        roundedOutline(draft, radius: 3, frame: frame)
                            .stroke(Color.accentColor, lineWidth: 2.5)
                    }
                }
                .animation(.easeInOut(duration: 0.8), value: model.scanning == nil)
            }
            .contentShape(Rectangle())
            .clipped()
            .gesture(dragGesture(frame: frame))
            // A pinch on the trackpad zooms about the place of the pinch.
            // While the scanner works, the zoom stays as it is, because the scan drawings do not follow a zoom change.
            .simultaneousGesture(
                MagnifyGesture()
                    .onChanged { value in
                        guard !model.busy else { return }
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
            // The preview and the scan show the whole bed.
            .onChange(of: model.busy) { _, busy in
                if busy { withAnimation(.easeInOut(duration: 0.3)) { zoom.reset() } }
            }
            .onContinuousHover { phase in hover(phase, frame: frame) }
        }
        .focusable()
        .focusEffectDisabled()
        .onDeleteCommand { model.deleteSelected() }
        // Command and plus or minus zoom about the middle of the view. Command and 0 shows the whole bed.
        .onKeyPress(characters: ["+", "=", "-", "0"]) { press in
            guard press.modifiers.contains(.command), !model.busy else { return .ignored }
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

    // MARK: Layers

    /// The preview, or an empty bed without one.
    @ViewBuilder
    private func previewLayers(shown: Double, frame: CGRect) -> some View {
        // During a scan the preview shows without the colour correction.
        // The corrected photo comes in behind the scan line, as the scanner reads it.
        let scanning = model.scanning != nil
        if let preview = (scanning ? nil : model.restoredPreview) ?? model.shownPreview {
            // A preview in progress shows down to the smooth read line. The scanner reads the unturned image from the top.
            previewImage(preview, shownTo: model.running == .preview ? shown : 1, frame: frame)
            if let progress = model.scanning {
                // During a scan the part of each box that the scanner did not read yet is out of focus.
                // The photo comes into focus behind the scan line. The page around the boxes stays sharp.
                let read = readPart(progress, shown: shown, frame: frame)
                let unread = scannedBoxes(progress, frame: frame).subtracting(read)
                previewImage(preview, shownTo: 1, frame: frame)
                    .blur(radius: Self.scanBlur)
                    .mask { unread.fill() }
                    .transition(.opacity)
                if let restored = model.restoredPreview {
                    previewImage(restored, shownTo: 1, frame: frame)
                        .mask { read.fill() }
                }
            }
        } else {
            Rectangle()
                .fill(Color(nsColor: .textBackgroundColor).opacity(0.4))
                .frame(width: frame.width, height: frame.height)
                .offset(x: frame.minX, y: frame.minY)
        }
    }

    /// The bright line where the scanner reads, during a preview and during a scan.
    /// During a scan, a shade and a shadow also lift the photos from the page.
    @ViewBuilder
    private func readLine(shown: Double, frame: CGRect) -> some View {
        if model.running == .preview, model.preview != nil {
            // A preview in progress has the same bright line as a scan, across the whole bed at the edge of the image.
            let line = linePath(at: Double(Bed.height) * shown, frame: frame)
            glowingLine(line)
        }
        if let progress = model.scanning {
            let readTo = progress.readTo(shown)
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
    }

    /// The frames of the boxes that have no file yet.
    @ViewBuilder
    private func boxFrames(frame: CGRect) -> some View {
        let ordered = model.stackOrder
        // The selected box always hides the frames under it. The hovered box hides them too,
        // for as long as the pointer is over it. Other boxes keep all their frames,
        // so a frame cannot stay hidden under another box.
        let hoveredBox = model.busy ? nil : model.page.boxes.first { $0.id == model.hovered }
        let selectedBox = model.page.boxes.first { $0.id == model.page.selection }
        let hoverCover = hoveredBox.map { outline($0, frame: frame) } ?? Path()
        let selectedCover = selectedBox.map { outline($0, frame: frame) } ?? Path()
        ForEach(ordered.filter { model.page.scanned[$0.id] == nil }) { box in
            let id = box.id
            let cover = id == selectedBox?.id ? Path()
                : id == hoveredBox?.id ? selectedCover
                : hoverCover.union(selectedCover)
            boxView(box, cover: cover, frame: frame)
        }
        .transition(.opacity)
    }

    /// The box under the pointer shows its photo row with a highlight, and the pointer shows what a drag there does.
    private func hover(_ phase: HoverPhase, frame: CGRect) {
        guard case .active(let location) = phase else {
            zoom.pointer = nil
            if model.hovered != nil { model.hovered = nil }
            NSCursor.arrow.set()
            return
        }
        zoom.pointer = location
        let bedPoint = toBed(location, frame: frame)
        let under = model.stackOrder.last { model.hasRow($0) && $0.contains(bedPoint) }?.id
        if model.hovered != under { model.hovered = under }
        switch gesture.editor.pointer(at: location, page: model.editPage, view: bedView(frame)) {
        case .arrow: NSCursor.arrow.set()
        case .openHand: NSCursor.openHand.set()
        case .iBeam: NSCursor.iBeam.set()
        case .turn(let angle): NSCursor.turn(toward: angle).set()
        case .resizeUpDown: NSCursor.resizeUpDown.set()
        case .resizeLeftRight: NSCursor.resizeLeftRight.set()
        case .corner(let left, let top):
            let position: NSCursor.FrameResizePosition = top ? (left ? .topLeft : .topRight) : (left ? .bottomLeft : .bottomRight)
            NSCursor.frameResize(position: position, directions: .all).set()
        }
    }

    @ViewBuilder
    private func boxView(_ box: CropBox, cover: Path, frame: CGRect) -> some View {
        let selected = box.id == model.page.selection
        let file = model.page.scanned[box.id]
        let hovered = box.id == model.hovered && !model.busy
        // The selected box is blue, and the other boxes are grey. A scanned box stays green.
        // The hovered box has a live frame of light. See hoverFrame.
        let color = file != nil ? Color.green
            : selected ? Color.accentColor
            : Color(white: 0.5)
        // All frames have the same width.
        let width: CGFloat = 2.5
        // The corners have no handles. A drag near a corner of the selected box still moves the corner.
        let outline = roundedOutline(box, radius: 3, frame: frame)
        let visible = Path(CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)).subtracting(cover)
        // The boxes have no fill, so the photo shows its true colours, also while the user tries the corrections.
        // The box has no number label. The hover link between the rows and the boxes shows which row is which photo.
        // The live frame fades in when the pointer comes onto the box, and fades out when the pointer goes.
        // The plain frame fades the other way, so the change has no jump.
        let live = hovered && !selected && file == nil
        ZStack {
            outline.stroke(color, lineWidth: width)
                .opacity(live ? 0 : 1)
            if live {
                hoverFrame(outline)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.45), value: live)
        .mask { visible.fill() }
    }

    /// The live frame of the hovered box.
    /// A thin white line and a dark halo outside it show the frame on light and on dark photos.
    /// Wide, soft lights drift around the box, and they show only on the frame line and outside the box.
    /// The photo itself stays as it is. Each light changes its speed and its strength in its own rhythm.
    private func hoverFrame(_ outline: Path) -> some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let lights = driftingLights(over: outline.boundingRect, at: t)
            let outside = Path(CGRect(x: -10_000, y: -10_000, width: 20_000, height: 20_000)).subtracting(outline)
            ZStack {
                outline.stroke(Color.black.opacity(0.4), lineWidth: 5).blur(radius: 2)
                    .mask { outside.fill() }
                outline.stroke(Color.white.opacity(0.45), lineWidth: 1.5)
                ZStack {
                    lights.mask { outline.stroke(lineWidth: 26).blur(radius: 10) }
                        .mask { outside.fill() }
                        .opacity(0.7)
                    lights.mask { outline.stroke(lineWidth: 2.5) }
                }
                .compositingGroup()
                .blendMode(.plusLighter)
            }
        }
        .allowsHitTesting(false)
    }

    /// Wide, soft white lights that go around a rectangle, near its edges.
    private func driftingLights(over rect: CGRect, at t: Double) -> some View {
        let size = max(rect.width, rect.height)
        return ZStack {
            ForEach(Self.drifts.indices, id: \.self) { index in
                let drift = Self.drifts[index]
                // The angle has a steady part and a slow wave, so the light hurries, slows down and sometimes stops.
                let angle = drift.offset + t * 2 * .pi / drift.period + drift.surge * sin(t * 2 * .pi / drift.surgePeriod)
                let x = rect.midX + rect.width * 0.55 * cos(angle)
                let y = rect.midY + rect.height * 0.55 * sin(angle)
                let swell = 0.5 + 0.5 * sin(t * 2 * .pi / drift.pulse + drift.offset * 3)
                let radius = size * drift.reach * (0.7 + 0.5 * swell)
                RadialGradient(colors: [.white.opacity(0.4 + 0.6 * swell), .white.opacity(0)],
                               center: .center, startRadius: 0, endRadius: radius)
                    .frame(width: radius * 2, height: radius * 2)
                    .position(x: x, y: y)
            }
        }
    }

    /// The lights on the hovered frame: a start angle, seconds for one round (negative goes back),
    /// the size and the seconds of the speed wave, seconds for one pulse, and the radius as a part of the size of the box.
    /// The periods have no common factor, so the pattern does not repeat soon.
    private static let drifts: [(offset: Double, period: Double, surge: Double, surgePeriod: Double, pulse: Double, reach: Double)] = [
        (0.0, 4.1, 1.6, 6.3, 2.7, 0.4),
        (2.1, -5.3, 1.2, 4.7, 3.9, 0.32),
        (4.2, 3.3, 1.9, 7.9, 3.1, 0.36),
    ]

    /// The caption of a scanned photo, at the bottom of the photo. A click on the photo opens a field for it.
    /// Return saves the text and closes the field. Tab saves the text and goes on to the next photo of the page.
    @ViewBuilder
    private func captionView(_ box: CropBox, frame: CGRect) -> some View {
        let points = box.corners.map { toView($0, frame: frame) }
        let left = points.map(\.x).min() ?? 0, right = points.map(\.x).max() ?? 0
        let bottom = points.map(\.y).max() ?? 0
        let width = max(120, min(right - left - 16, 420))
        if model.editingCaption == box.id {
            TextField("Kuvateksti", text: $model.captionDraft, prompt: Text("Kuvateksti"))
                .labelsHidden()
                .textFieldStyle(.plain)
                .focused($captionFocused)
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(width: width)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .shadow(color: .black.opacity(0.3), radius: 4, y: 1)
                .position(x: (left + right) / 2, y: bottom - 22)
                // The preview has the focus at the click. The field takes it a moment later.
                .onAppear {
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(50))
                        captionFocused = true
                    }
                }
                .onSubmit { model.commitCaption() }
                .onExitCommand { model.commitCaption() }
                .onKeyPress(.tab) {
                    let next = model.scannedBox(after: box.id)
                    model.commitCaption()
                    if let next { model.editCaption(of: next) }
                    return .handled
                }
        } else if let file = model.page.scanned[box.id], case let caption = model.handoff.caption(of: file), !caption.isEmpty {
            Text(caption)
                .font(.callout)
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .frame(maxWidth: width)
                .position(x: (left + right) / 2, y: bottom - 22)
                .allowsHitTesting(false)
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
        model.page.boxes.filter { progress.ids.contains($0.id) }
            .reduce(Path()) { $0.union(outline($1, frame: frame)) }
    }

    /// The part of the boxes of a scan that the scanner read, as a path in the view.
    private func readPart(_ progress: ScanModel.ScanProgress, shown: Double, frame: CGRect) -> Path {
        let readTo = progress.readTo(shown)
        return bandPath(top: Double(progress.area.y), bottom: readTo, frame: frame)
            .intersection(scannedBoxes(progress, frame: frame))
    }

    private func outline(_ box: CropBox, frame: CGRect) -> Path {
        Path { path in
            path.addLines(box.corners.map { toView($0, frame: frame) })
            path.closeSubpath()
        }
    }

    /// The outline of a box with round corners of a radius in view points.
    private func roundedOutline(_ box: CropBox, radius: CGFloat, frame: CGRect) -> Path {
        let points = box.corners.map { toView($0, frame: frame) }
        let count = points.count
        return Path { path in
            // Start at the middle of the last side, so each corner gets its arc.
            let last = points[count - 1], first = points[0]
            path.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
            for index in 0..<count {
                path.addArc(tangent1End: points[index], tangent2End: points[(index + 1) % count], radius: radius)
            }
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

    /// A band across the whole bed from one bed row to another, as a path in the view.
    /// A band of zero height is a line.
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
    /// SwiftUI gives no events of the scroll wheel to a view that does not scroll, so a local event monitor reads them.
    private func installScrollMonitor(fitted: @escaping () -> CGRect) {
        guard zoom.monitor == nil else { return }
        let zoom = zoom
        let model = model
        zoom.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            guard let pointer = zoom.pointer else { return event }
            if model.busy { return nil }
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

    private func bedView(_ frame: CGRect) -> BedView {
        BedView(frame: frame, turns: model.turns)
    }

    private func toView(_ point: CGPoint, frame: CGRect) -> CGPoint {
        bedView(frame).toView(point)
    }

    private func toBed(_ point: CGPoint, frame: CGRect) -> CGPoint {
        bedView(frame).toBed(point)
    }

    // MARK: Gestures

    /// The box editor does the work of the drag. The canvas gives it the events and puts its result in the model.
    private func dragGesture(frame: CGRect) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                let view = bedView(frame)
                if gesture.editor.drag == nil {
                    gesture.before = model.editState
                    // A click outside the open caption field saves its text.
                    if !model.busy && model.preview != nil { model.commitCaption() }
                }
                var page = model.editPage
                gesture.editor.follow(to: value.location, from: value.startLocation, page: &page, view: view)
                model.page.apply(page)
                if gesture.editor.isMoving { NSCursor.closedHand.set() }
            }
            .onEnded { value in
                let moved = gesture.editor.isMoving
                var page = model.editPage
                let (request, undoName) = gesture.editor.end(at: value.location, time: Date(),
                                                             doubleClickInterval: NSEvent.doubleClickInterval,
                                                             page: &page, view: bedView(frame))
                model.page.apply(page)
                switch request {
                case .none: break
                case .findPhoto(let point): model.findPhoto(at: point)
                case .refit(let id, let point): model.refit(id, at: point)
                case .editCaption(let id): model.editCaption(of: id)
                }
                // One drag, with the clicks and double clicks that end it, is one step to undo.
                if let before = gesture.before {
                    model.recordUndo(from: before, name: undoName)
                    gesture.before = nil
                }
                // After a move, the pointer shows an open hand again, because it is still over the box.
                if moved { NSCursor.openHand.set() }
            }
    }
}
