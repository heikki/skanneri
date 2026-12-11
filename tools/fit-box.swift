import CoreGraphics
import Foundation
import ImageIO

/// Fits the edges of one photo near a box that you give, and prints the paper edge and the picture edge.
/// Use it to find the true box of a photo that the detection misses.
/// Usage: tools/run.sh fit-box <preview.jpg> <centre x> <centre y> <width> <height> [angle]. The values are in 1/1200 inch.
@main
enum FitBox {
    static func main() {
        let arguments = CommandLine.arguments
        let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arguments[1]) as CFURL, nil)!
        let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        let values = arguments[2...].map { Double($0)! }
        let rough = CropBox(center: CGPoint(x: values[0], y: values[1]), size: CGSize(width: values[2], height: values[3]),
                            angle: values.count > 4 ? values[4] : 0)
        guard let grey = GreyImage(image), let result = EdgeFit.refine(rough, in: grey) else {
            print("no fit")
            return
        }
        for (name, box) in [("paper", result.paper), ("picture", result.picture)] {
            print(String(format: "%@  %5.0f %5.0f  %5.0f x %5.0f  %5.2f°", name, box.center.x, box.center.y,
                         box.size.width, box.size.height, box.angle))
        }
    }
}
