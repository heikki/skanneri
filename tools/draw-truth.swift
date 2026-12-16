import AppKit
import CoreGraphics
import Foundation
import ImageIO

/// Draws the checked paper boxes of `detect-truth.txt` in green, the checked picture boxes of `picture-truth.txt` in blue,
/// and the paper boxes that the detection finds as red dashes. With MARGIN=0 the red dashes are the picture boxes.
/// Usage: tools/run.sh draw-truth <out folder> <previews>
@main
enum DrawTruth {
    static func main() async throws {
        let truth = try Truth.readTruth("tools/detect-truth.txt")
        let pictures = (try? Truth.readTruth("tools/picture-truth.txt")) ?? [:]
        let folder = CommandLine.arguments[1]
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        // MARGIN=0 draws the detected picture boxes in place of the paper boxes.
        let margin = Double(ProcessInfo.processInfo.environment["MARGIN"] ?? "") ?? CropMargin.paperEdge
        for path in CommandLine.arguments.dropFirst(2) {
            let name = (path as NSString).lastPathComponent
            guard let photos = truth[name] else { continue }
            let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            let found = ProcessInfo.processInfo.environment["NODETECT"] != nil ? [] : try await AutoCrop.detect(in: image, margin: margin)
            // Draw at twice the preview size, so that the lines and numbers are clear.
            let zoom = 2.0
            let w = Int(Double(image.width) * zoom), h = Int(Double(image.height) * zoom)
            let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            let scale = Double(w) / Double(Bed.width)
            func point(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * scale, y: Double(h) - p.y * scale) }
            func outline(_ box: CropBox, _ color: CGColor, _ width: Double, dash: Bool) {
                context.setStrokeColor(color)
                context.setLineWidth(width)
                context.setLineDash(phase: 0, lengths: dash ? [10, 6] : [])
                context.addLines(between: box.corners.map(point))
                context.closePath()
                context.strokePath()
            }
            for box in found { outline(box, CGColor(red: 1, green: 0.1, blue: 0.1, alpha: 1), 2, dash: true) }
            for box in photos { outline(box, CGColor(red: 0.1, green: 0.9, blue: 0.2, alpha: 1), 2, dash: false) }
            for box in pictures[name] ?? [] { outline(box, CGColor(red: 0.1, green: 0.5, blue: 1, alpha: 1), 2, dash: false) }
            // Number each true box at its centre.
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            for (index, box) in photos.enumerated() {
                let text = NSAttributedString(string: "\(index + 1)", attributes: [
                    .font: NSFont.boldSystemFont(ofSize: 40), .foregroundColor: NSColor.systemGreen,
                    .strokeColor: NSColor.black, .strokeWidth: -3])
                let c = point(box.center)
                text.draw(at: CGPoint(x: c.x - text.size().width / 2, y: c.y - text.size().height / 2))
            }
            let out = URL(fileURLWithPath: folder).appendingPathComponent((name as NSString).deletingPathExtension + "-truth.png")
            let destination = CGImageDestinationCreateWithURL(out as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(destination, context.makeImage()!, nil)
            CGImageDestinationFinalize(destination)
            print(out.path)
        }
    }
}
