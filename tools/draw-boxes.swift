import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Draws the boxes on a preview, two times larger: the boxes that Vision found in red, the final boxes in green.
/// Usage: tools/run.sh draw-boxes <preview.jpg> <out.png> [margin]. The margin is 2.5 if not given.
@main
enum DrawBoxes {
    static func main() throws {
        let arguments = CommandLine.arguments
        let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        AutoCrop.rawMode = true
        let raw = try AutoCrop.detectRough(in: image)
        AutoCrop.rawMode = false
        let final = try AutoCrop.detect(in: image, margin: arguments.count > 3 ? Double(arguments[3])! : 2.5)
        let zoom = 2.0
        let width = Int(Double(image.width) * zoom)
        let height = Int(Double(image.height) * zoom)
        let scale = Double(image.width) / Double(Bed.width) * zoom
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        func draw(_ box: CropBox, _ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ lineWidth: CGFloat) {
            // The bed origin is the top left corner, and the context origin is the bottom left corner.
            let points = box.corners.map { CGPoint(x: $0.x * scale, y: Double(height) - $0.y * scale) }
            context.setStrokeColor(CGColor(red: red, green: green, blue: blue, alpha: 1))
            context.setLineWidth(lineWidth)
            context.addLines(between: points + [points[0]])
            context.strokePath()
        }
        let bedArea = Double(Bed.width * Bed.height)
        // A box over most of the bed is the album page, not a photo.
        for box in raw where AutoCrop.area(box) / bedArea < 0.6 { draw(box, 1, 0.2, 0.2, 1.5) }
        for box in final { draw(box, 0.2, 1, 0.3, 3) }
        let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: arguments[2]) as CFURL,
                                                          UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
    }
}
