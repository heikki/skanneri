import CoreGraphics
import Foundation
import ImageIO

/// Prints the detected boxes of each preview: the count, then the centre and the size in 1/1200 inch and the angle.
/// Usage: tools/run.sh detect [--margin <value>] <preview.jpg>... The margin is the value of the Rajaus slider, 2.5 if not given.
@main
enum Detect {
    static func main() async throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var margin = 2.5
        if arguments.first == "--margin", arguments.count > 1 {
            margin = Double(arguments[1]) ?? margin
            arguments.removeFirst(2)
        }
        for path in arguments {
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                print((path as NSString).lastPathComponent, "cannot read")
                continue
            }
            let boxes = try await AutoCrop.detect(in: image, margin: margin)
            print((path as NSString).lastPathComponent, boxes.count)
            for box in boxes {
                print(String(format: "  %5.0f %5.0f  %5.0f x %5.0f  %5.2f°", box.center.x, box.center.y,
                             box.size.width, box.size.height, box.angle))
            }
        }
    }
}
