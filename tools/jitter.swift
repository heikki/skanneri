import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Runs the detection on copies of a preview that are shifted by parts of a pixel and made lighter or darker.
/// Two previews of the same page differ in the same small ways, so a fit that changes here is fragile.
/// It prints the box sizes at the picture edge, in 1/1200 inch, for each copy.
/// Usage: tools/run.sh jitter <preview.jpg> [margin]. The margin is 0 (the picture edge) if not given.
@main
enum Jitter {
    static func main() async throws {
        let arguments = CommandLine.arguments
        let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil)!
        let image = CIImage(cgImage: CGImageSourceCreateImageAtIndex(source, 0, nil)!)
        let margin = arguments.count > 2 ? Double(arguments[2])! : 0
        let context = CIContext()
        for dx in [0.0, 0.25, 0.5, 0.75] {
            for dy in [0.0, 0.5] {
                for exposure in [-0.15, 0.0, 0.15] {
                    let copy = image.clampedToExtent().transformed(by: CGAffineTransform(translationX: dx, y: dy))
                        .applyingFilter("CIExposureAdjust", parameters: ["inputEV": exposure])
                        .cropped(to: image.extent)
                    let boxes = try await AutoCrop.detect(in: context.createCGImage(copy, from: image.extent)!, margin: margin)
                        .sorted { ($0.center.y, $0.center.x) < ($1.center.y, $1.center.x) }
                    let sizes = boxes.map { String(format: "%4.0fx%4.0f", $0.size.width, $0.size.height) }
                    print(String(format: "dx %.2f dy %.1f ev %+.2f  ", dx, dy, exposure) + sizes.joined(separator: "  "))
                }
            }
        }
    }
}
