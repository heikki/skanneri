import CoreGraphics
import Foundation

/// Tests the corrected preview: the found corrections, the layers on top of each other, and the reuse of the last image.
/// The page is made up: a white bed with a faded colour photo and a faded grey photo. Each check prints "ok" or "FAIL".
/// Usage: tools/run.sh preview-correction-test
@main
enum PreviewCorrectionTest {
    nonisolated(unsafe) static var failures = 0

    static func check(_ condition: Bool, _ name: String) {
        if !condition { failures += 1 }
        print(condition ? "ok  " : "FAIL", name)
    }

    static let scale = 75.0 / Double(Bed.unitsPerInch)

    /// A 75 dpi image of the whole bed. Each photo is a faded colour with a lighter middle, so a correction has levels to stretch.
    /// A photo can give its own middle colour. A colour photo needs a middle of a different hue:
    /// with one hue only, FadeRestore sees a tinted black and white print.
    static func bed(_ photos: [(CropBox, (Double, Double, Double), (Double, Double, Double)?)]) -> CGImage {
        let width = Int(Double(Bed.width) * scale), height = Int(Double(Bed.height) * scale)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (box, (r, g, b), middle) in photos {
            func rect(_ part: Double) -> CGRect {
                CGRect(x: (box.center.x - box.size.width * part / 2) * scale,
                       y: Double(height) - (box.center.y + box.size.height * part / 2) * scale,
                       width: box.size.width * part * scale, height: box.size.height * part * scale)
            }
            context.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
            context.fill(rect(1))
            let (mr, mg, mb) = middle ?? (r / 2 + 0.5, g / 2 + 0.5, b / 2 + 0.5)
            context.setFillColor(CGColor(red: mr, green: mg, blue: mb, alpha: 1))
            context.fill(rect(0.5))
        }
        return context.makeImage()!
    }

    /// The colour of the image at a bed point.
    static func color(_ image: CGImage, at point: CGPoint) -> [UInt8] {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        let x = Double(Int(point.x * scale)), y = Double(image.height - 1 - Int(point.y * scale))
        context.draw(image, in: CGRect(x: -x, y: -y, width: Double(image.width), height: Double(image.height)))
        return Array(pixel[0..<3])
    }

    static func main() {
        let faded = CropBox(center: CGPoint(x: 3000, y: 3000), size: CGSize(width: 4800, height: 3600))
        let grey = CropBox(center: CGPoint(x: 7000, y: 9000), size: CGSize(width: 3600, height: 4800))
        let preview = bed([(faded, (0.7, 0.45, 0.4), (0.45, 0.6, 0.75)), (grey, (0.5, 0.5, 0.5), nil)])
        var correction = PreviewCorrection()

        check(correction.foundKind(for: faded, in: preview) == .color, "a faded colour photo gets the colour correction")
        check(correction.foundKind(for: grey, in: preview) == .mono, "a faded grey photo gets the black and white correction")

        // The middle of the faded photo changes, and the page and the photo without a correction stay.
        let middle = CGPoint(x: 3000, y: 3000)
        let edge = CGPoint(x: 3000 - 2000, y: 3000)
        let page = CGPoint(x: 9000, y: 1000)
        let layers = [PreviewCorrection.Layer(box: faded, kind: .color), PreviewCorrection.Layer(box: grey, kind: .off)]
        let image = correction.image(preview: preview, shown: preview, layers: layers)
        check(image.map { color($0, at: edge) != color(preview, at: edge) } == true, "the corrected photo changes")
        check(image.map { color($0, at: page) == color(preview, at: page) } == true, "the page stays")
        check(image.map { color($0, at: CGPoint(x: 7000, y: 9000)) == color(preview, at: CGPoint(x: 7000, y: 9000)) } == true,
              "a photo without a correction stays")

        // The same input gives back the same image. A change gives a new image.
        let again = correction.image(preview: preview, shown: preview, layers: layers)
        check(image != nil && again === image, "the same input gives the same image again")
        let mono = [PreviewCorrection.Layer(box: faded, kind: .mono), PreviewCorrection.Layer(box: grey, kind: .off)]
        let other = correction.image(preview: preview, shown: preview, layers: mono)
        check(other != nil && other !== image, "a change of a correction gives a new image")
        check(other.map { let c = color($0, at: middle); return c[0] == c[1] && c[1] == c[2] } == true,
              "the black and white correction makes the photo grey")

        // A box without a correction on top covers the photo under it.
        let cover = CropBox(center: CGPoint(x: 1500, y: 3000), size: CGSize(width: 1600, height: 1600))
        let covered = correction.image(preview: preview, shown: preview,
                                       layers: [PreviewCorrection.Layer(box: cover, kind: .off)] + layers)
        check(covered.map { color($0, at: edge) == color(preview, at: edge) } == true, "the top box covers the box under it")
        check(covered.map { color($0, at: CGPoint(x: 4500, y: 3000)) != color(preview, at: CGPoint(x: 4500, y: 3000)) } == true,
              "the box under it keeps its correction outside the top box")

        // A new page forgets the corrections.
        correction.forget()
        let fresh = correction.image(preview: preview, shown: preview, layers: layers)
        check(fresh != nil && fresh !== image, "a new page draws again")

        print(failures == 0 ? "All checks passed" : "\(failures) checks failed")
        if failures > 0 { exit(1) }
    }
}
