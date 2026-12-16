import CoreGraphics
import Foundation
import ImageIO

/// Looks for glitch lines in saved photos and prints them.
/// Usage: seam-check [--raw] <image>...
/// A saved photo is turned straight, so its lines can lean a little. Without --raw the check tries angles from
/// -3 to 3 degrees. With --raw it looks at 0 degrees only, as the app does with the raw scan.
@main
struct SeamCheckTool {
    static func main() {
        var arguments = Array(CommandLine.arguments.dropFirst())
        let raw = arguments.first == "--raw"
        if raw { arguments.removeFirst() }
        let angles = raw ? [0.0] : stride(from: -3.0, through: 3.0, by: 0.05).map { ($0 * 100).rounded() / 100 }
        for path in arguments {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                print("\(path): cannot read")
                continue
            }
            // Keep away from the edges of the photo, as the app does.
            let inside = CGRect(x: 0, y: 0, width: image.width, height: image.height)
                .insetBy(dx: Double(image.width) * 0.04, dy: Double(image.height) * 0.04)
            let start = Date()
            let seams = SeamCheck.find(in: image, regions: [inside], angles: angles)
            let time = String(format: "%.2f s", Date().timeIntervalSince(start))
            let name = (path as NSString).lastPathComponent
            if seams.isEmpty { print("\(name): no lines (\(time))") }
            for seam in seams {
                print(String(format: "%@: LINE row %d, angle %.2f, strength %.1f, score %.1f (%@)",
                             name, seam.row, seam.angle, seam.strength, seam.score, time))
            }
        }
    }
}
