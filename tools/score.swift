import CoreGraphics
import CoreImage
import Foundation
import ImageIO

/// Compares the detection with the true photo boxes in tools/detect-truth.txt.
/// It runs the detection on each preview and on copies that are shifted by parts of a pixel and made lighter or darker.
/// Two previews of the same page differ in the same small ways, so each copy must give the same photos.
/// For each preview it prints the copies that found all photos correctly, the missed photos, the extra boxes,
/// the photos whose box is more than 2 mm off, and the largest corner error of a found photo.
/// Usage: tools/run.sh score [--quick] [--picture] [preview.jpg...]. Without previews it uses every preview in the truth file.
/// With --quick it does not make the copies.
/// With --picture it compares the picture edges at margin 0 with the checked boxes in tools/picture-truth.txt.
/// Without a white frame, the picture edge is the paper edge.
@main
enum Score {
    /// A found box with a corner farther than this from the true corner is wrong, in millimetres.
    static let tolerance = 2.0
    nonisolated(unsafe) static var verbose = ProcessInfo.processInfo.environment["VERBOSE"] != nil

    static func main() throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        var quick = false
        var picture = false
        while let flag = arguments.first, flag.hasPrefix("--") {
            if flag == "--quick" { quick = true }
            if flag == "--picture" { picture = true }
            arguments.removeFirst()
        }
        let truth = try readTruth(picture ? "tools/picture-truth.txt" : "tools/detect-truth.txt")
        let paths = arguments.isEmpty ? truth.keys.sorted().map { "testdata/" + $0 } : arguments
        let context = CIContext()
        var totals = (copies: 0, good: 0, missed: 0, extra: 0, wrong: 0)
        var worst = 0.0
        for path in paths {
            let name = (path as NSString).lastPathComponent
            guard let expected = truth[name] else {
                print(name, "has no true boxes")
                continue
            }
            guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
                  let original = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
                print(name, "cannot read")
                continue
            }
            var copies = [original]
            if !quick {
                let image = CIImage(cgImage: original)
                for dx in [0.0, 0.25, 0.5, 0.75] {
                    for dy in [0.0, 0.5] {
                        for exposure in [-0.15, 0.0, 0.15] where dx != 0 || dy != 0 || exposure != 0 {
                            let copy = image.clampedToExtent().transformed(by: CGAffineTransform(translationX: dx, y: dy))
                                .applyingFilter("CIExposureAdjust", parameters: ["inputEV": exposure])
                                .cropped(to: image.extent)
                            copies.append(context.createCGImage(copy, from: image.extent)!)
                        }
                    }
                }
            }
            var line = (good: 0, missed: 0, extra: 0, wrong: 0)
            var largest = 0.0
            for copy in copies {
                let found = try AutoCrop.detect(in: copy, margin: picture ? 0 : CropMargin.paperEdge)
                let result = compare(found, expected)
                line.missed += result.missed
                line.extra += result.extra
                line.wrong += result.wrong
                if result.missed + result.extra + result.wrong == 0 { line.good += 1 }
                largest = max(largest, result.largest)
            }
            print(name.padding(toLength: 24, withPad: " ", startingAt: 0) + String(format: "%3d/%-3d good  %3d missed  %3d extra  %3d wrong  max %.1f mm",
                         line.good, copies.count, line.missed, line.extra, line.wrong, largest))
            totals.copies += copies.count
            totals.good += line.good
            totals.missed += line.missed
            totals.extra += line.extra
            totals.wrong += line.wrong
            worst = max(worst, largest)
        }
        print("total".padding(toLength: 24, withPad: " ", startingAt: 0) + String(format: "%3d/%-3d good  %3d missed  %3d extra  %3d wrong  max %.1f mm",
                     totals.good, totals.copies, totals.missed, totals.extra, totals.wrong, worst))
    }

    /// Pairs each true box with the found box that has the smallest corner error.
    static func compare(_ found: [CropBox], _ expected: [CropBox]) -> (missed: Int, extra: Int, wrong: Int, largest: Double) {
        let unitsPerMM = Double(Bed.unitsPerInch) / 25.4
        var unused = found
        var missed = 0
        var wrong = 0
        var largest = 0.0
        for truth in expected {
            // A found box belongs to this photo if each centre lies in the other box.
            let candidates = unused.indices.filter {
                AutoCrop.contains(unused[$0], truth.center) && AutoCrop.contains(truth, unused[$0].center)
            }
            guard let best = candidates.min(by: { error(unused[$0], truth) < error(unused[$1], truth) }) else {
                missed += 1
                if verbose { print(String(format: "    missed %5.0f %5.0f", truth.center.x, truth.center.y)) }
                continue
            }
            let millimetres = error(unused[best], truth) / unitsPerMM
            if verbose { print(String(format: "    true %5.0f %5.0f  %5.0f x %5.0f  found %5.0f %5.0f  %5.0f x %5.0f %5.2f°  %.1f mm", truth.center.x, truth.center.y, truth.size.width, truth.size.height, unused[best].center.x, unused[best].center.y, unused[best].size.width, unused[best].size.height, unused[best].angle, millimetres)) }
            if millimetres > tolerance { wrong += 1 } else { largest = max(largest, millimetres) }
            unused.remove(at: best)
        }
        if verbose { for box in unused { print(String(format: "    extra %5.0f %5.0f  %5.0f x %5.0f", box.center.x, box.center.y, box.size.width, box.size.height)) } }
        return (missed, unused.count, wrong, largest)
    }

    /// The largest distance between matching corners, in 1/1200 inch. The corners can start at any side.
    static func error(_ a: CropBox, _ b: CropBox) -> Double {
        let first = a.corners
        let second = b.corners
        return (0..<4).map { shift in
            (0..<4).map { hypot(first[$0].x - second[($0 + shift) % 4].x, first[$0].y - second[($0 + shift) % 4].y) }.max()!
        }.min()!
    }

    /// Reads the true boxes in the format of tools/detect.swift: a line with the preview name, then one line for each box.
    static func readTruth(_ path: String) throws -> [String: [CropBox]] {
        var result: [String: [CropBox]] = [:]
        var current: String?
        for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
            if !line.hasPrefix(" ") {
                current = String(line.split(separator: " ")[0])
                result[current!] = []
                continue
            }
            let numbers = line.replacingOccurrences(of: "x", with: " ").replacingOccurrences(of: "°", with: " ")
                .split(separator: " ").compactMap { Double($0) }
            guard let current, numbers.count == 5 else { continue }
            result[current]!.append(CropBox(center: CGPoint(x: numbers[0], y: numbers[1]),
                                            size: CGSize(width: numbers[2], height: numbers[3]), angle: numbers[4]))
        }
        return result
    }
}
