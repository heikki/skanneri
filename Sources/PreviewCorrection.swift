import CoreGraphics
import Foundation

/// The preview with the correction of faded colours in each box, as the photo rows choose it.
/// It keeps the correction found in the preview for each box, and the last image that it drew.
/// The same input gives back the same image without a new drawing, so the views can ask for it at each change.
struct PreviewCorrection {
    /// A box with the correction that the preview shows in it.
    struct Layer: Equatable {
        var box: CropBox
        var kind: FadeRestore.Kind
    }

    /// The correction found in the preview for each box, with the box as it was then. A box that moves gets a new measurement.
    private var found: [CropBox.ID: (box: CropBox, kind: FadeRestore.Kind)] = [:]
    /// The measured correction of each layer, with the layer as it was then.
    private var corrections: [CropBox.ID: (layer: Layer, correction: FadeRestore.Correction?)] = [:]
    private var last: (key: Key, image: CGImage?)?

    private struct Key: Equatable {
        var preview: ObjectIdentifier
        var shown: ObjectIdentifier
        var layers: [Layer]
    }

    /// The resolution of a preview. The preview shows the whole bed, so the resolution comes from its width.
    static func dpi(of preview: CGImage) -> Int {
        Int((Double(preview.width) * Double(Bed.unitsPerInch) / Double(BedRect.full.width)).rounded())
    }

    /// The correction that the preview shows for the box when the user did not choose one.
    mutating func foundKind(for box: CropBox, in preview: CGImage) -> FadeRestore.Kind {
        if let found = found[box.id], found.box == box { return found.kind }
        var kind = FadeRestore.Kind.color
        if let part = Output.crop(ScanResult(image: preview, area: .full, dpi: Self.dpi(of: preview)), to: box) {
            kind = FadeRestore.kind(of: part)
        }
        found[box.id] = (box, kind)
        return kind
    }

    /// Forgets all measurements. A new page has new photos.
    mutating func forget() {
        found = [:]
        corrections = [:]
        last = nil
    }

    /// Draws the correction of each layer into a copy of the shown preview.
    /// `preview` is the preview with the white frame of the scanner. The corrections are measured on it.
    /// `shown` is the preview as the canvas shows it. It has the same size.
    /// The layers go from the top down. Each pixel gets the correction of the top layer only.
    /// A layer without a correction still covers the layers under it.
    /// The preview is small, so this is fast enough to follow a box that the user drags.
    mutating func image(preview: CGImage, shown: CGImage, layers: [Layer]) -> CGImage? {
        let key = Key(preview: ObjectIdentifier(preview), shown: ObjectIdentifier(shown), layers: layers)
        if let last, last.key == key { return last.image }
        let image = draw(preview: preview, shown: shown, layers: layers)
        last = (key, image)
        return image
    }

    private mutating func correction(for layer: Layer, source: ScanResult) -> FadeRestore.Correction? {
        guard layer.kind != .off else { return nil }
        if let known = corrections[layer.box.id], known.layer == layer { return known.correction }
        let correction = Output.crop(source, to: layer.box).flatMap { FadeRestore.correction(layer.kind, for: $0) }
        corrections[layer.box.id] = (layer, correction)
        return correction
    }

    private mutating func draw(preview: CGImage, shown: CGImage, layers: [Layer]) -> CGImage? {
        guard var pixels = FadeRestore.Pixels(shown, width: shown.width, height: shown.height) else { return nil }
        let source = ScanResult(image: preview, area: .full, dpi: Self.dpi(of: preview))
        let unitsPerPixel = Double(BedRect.full.width) / Double(shown.width)
        // The loop goes from the top layer down and marks each pixel that a layer took.
        var taken = [Bool](repeating: false, count: pixels.width * pixels.height)
        for layer in layers {
            let correction = correction(for: layer, source: source)
            // The corners in pixels of the preview. The box is convex, so a point is inside when it is on the same side of all four sides.
            let corners = layer.box.corners.map { CGPoint(x: $0.x / unitsPerPixel, y: $0.y / unitsPerPixel) }
            let xs = corners.map(\.x), ys = corners.map(\.y)
            let x0 = max(Int(xs.min()!), 0), x1 = min(Int(xs.max()!.rounded(.up)), pixels.width - 1)
            let y0 = max(Int(ys.min()!), 0), y1 = min(Int(ys.max()!.rounded(.up)), pixels.height - 1)
            guard x0 <= x1, y0 <= y1 else { continue }
            let width = pixels.width
            taken.withUnsafeMutableBufferPointer { taken in
            pixels.bytes.withUnsafeMutableBufferPointer { p in
                for y in y0...y1 {
                    for x in x0...x1 {
                        let point = CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)
                        var positive = 0, negative = 0
                        for k in 0..<4 {
                            let a = corners[k], b = corners[(k + 1) % 4]
                            let cross = (b.x - a.x) * (point.y - a.y) - (b.y - a.y) * (point.x - a.x)
                            if cross > 0 { positive += 1 } else if cross < 0 { negative += 1 }
                        }
                        let index = y * width + x
                        if (positive == 0 || negative == 0) && !taken[index] {
                            taken[index] = true
                            if let correction { FadeRestore.apply(correction, to: p, at: index * 4) }
                        }
                    }
                }
            }
            }
        }
        return pixels.image()
    }
}
