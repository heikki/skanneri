import CoreGraphics
import Foundation

/// Prints the time of each step of the detection for each preview, in milliseconds.
/// The steps run one after the other here, so each time is the cost of that step alone.
/// The detection in the app runs the scales and the masks at the same time. The last line gives that time.
/// Usage: tools/run.sh time-detect [--runs <count>] <preview.jpg>... Each time is the median of the runs. The default is 3 runs.
@main
enum TimeDetect {
    static func main() async throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var runs = 3
        if arguments.first == "--runs", arguments.count > 1 {
            runs = Int(arguments[1]) ?? runs
            arguments.removeFirst(2)
        }
        let margin = 2.5
        var totals: [String: Double] = [:]
        var order: [String] = []
        for path in arguments {
            guard let image = Output.read(URL(fileURLWithPath: path)) else {
                print((path as NSString).lastPathComponent, "cannot read")
                continue
            }
            guard let grey = GreyImage(image) else { continue }
            var steps: [(String, () async throws -> Void)] = [("grey", { _ = GreyImage(image) })]
            for scale in AutoCrop.visionScales {
                steps.append(("rectangles \(scale)", { _ = try await AutoCrop.detectRough(in: image, grey: grey, scale: scale) }))
                steps.append(("rectangles+fit \(scale)", { _ = try await AutoCrop.detectOnce(in: image, grey: grey, margin: margin, scale: scale) }))
            }
            steps.append(("foreground", { _ = try await AutoCrop.foregroundPhotos(in: image, grey: grey, margin: margin) }))
            steps.append(("whole detection", { _ = try await AutoCrop.detect(in: image, margin: margin) }))
            print((path as NSString).lastPathComponent, "\(image.width) x \(image.height)")
            // One run first, so that Vision loads its models before the times.
            _ = try await AutoCrop.detect(in: image, margin: margin)
            for (name, step) in steps {
                var times: [Double] = []
                for _ in 0..<runs {
                    let start = ContinuousClock.now
                    try await step()
                    let elapsed = ContinuousClock.now - start
                    times.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
                }
                let median = times.sorted()[times.count / 2]
                print(String(format: "  %-22@ %7.0f ms", name as NSString, median))
                if totals[name] == nil { order.append(name) }
                totals[name, default: 0] += median
            }
        }
        print("All previews")
        for name in order { print(String(format: "  %-22@ %7.0f ms", name as NSString, totals[name]!)) }
    }
}
