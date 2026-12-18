import CoreGraphics
import Foundation

/// Times the edge fit alone on fixed rough boxes, and prints each fitted box with all its bits.
/// Vision can give other rough boxes from run to run. Fixed rough boxes let you compare two versions of the edge fit exactly.
/// Usage: tools/run.sh time-fit --save <rough.txt> <preview.jpg>... writes the rough boxes of Vision at each scale.
/// tools/run.sh time-fit [--runs <count>] <rough.txt> fits each rough box. The boxes go to the standard output,
/// the times to the standard error. Each time is the median of the runs. The default is 5 runs.
@main
enum TimeFit {
    static func main() async throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        if arguments.first == "--save", arguments.count > 2 {
            try await save(to: arguments[1], previews: Array(arguments[2...]))
            return
        }
        var runs = 5
        if arguments.first == "--runs", arguments.count > 1 {
            runs = Int(arguments[1]) ?? runs
            arguments.removeFirst(2)
        }
        guard let path = arguments.first else { return }
        try fit(load(path), runs: runs)
    }

    /// One preview and its rough boxes, in groups. The boxes of one group are the others of each box in it.
    struct Page {
        var path: String
        var groups: [[CropBox]]
    }

    static func save(to path: String, previews: [String]) async throws {
        var lines: [String] = []
        for preview in previews {
            guard let image = Output.read(URL(fileURLWithPath: preview)), let grey = GreyImage(image) else { continue }
            lines.append("preview \(preview)")
            for scale in AutoCrop.visionScales {
                lines.append("group")
                for box in try await AutoCrop.detectRough(in: image, grey: grey, scale: scale) {
                    let values = [box.center.x, box.center.y, box.size.width, box.size.height, box.angle]
                    lines.append(values.map { "\($0.bitPattern)" }.joined(separator: " "))
                }
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }

    static func load(_ path: String) throws -> [Page] {
        var pages: [Page] = []
        for line in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
            if line.hasPrefix("preview ") {
                pages.append(Page(path: String(line.dropFirst(8)), groups: []))
            } else if line == "group" {
                pages[pages.count - 1].groups.append([])
            } else {
                let v = line.split(separator: " ").map { Double(bitPattern: UInt64($0)!) }
                let box = CropBox(center: CGPoint(x: v[0], y: v[1]), size: CGSize(width: v[2], height: v[3]), angle: v[4])
                pages[pages.count - 1].groups[pages[pages.count - 1].groups.count - 1].append(box)
            }
        }
        return pages
    }

    static func fit(_ pages: [Page], runs: Int) throws {
        var total = 0.0
        for page in pages {
            guard let image = Output.read(URL(fileURLWithPath: page.path)), let grey = GreyImage(image) else { continue }
            var times: [Double] = []
            var results: [EdgeFit.Result?] = []
            for _ in 0..<runs {
                let start = ContinuousClock.now
                results = page.groups.flatMap { group in
                    group.map { box in EdgeFit.refine(box, in: grey, others: group.filter { $0.id != box.id }) }
                }
                let elapsed = ContinuousClock.now - start
                times.append(Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15)
            }
            let median = times.sorted()[times.count / 2]
            total += median
            let name = (page.path as NSString).lastPathComponent
            FileHandle.standardError.write(String(format: "%-28@ %4d fits %7.1f ms\n", name as NSString, results.count, median).data(using: .utf8)!)
            print(name)
            for result in results {
                guard let result else {
                    print("  none")
                    continue
                }
                let values: [Double] = [result.paper, result.picture].flatMap {
                    [Double($0.center.x), Double($0.center.y), Double($0.size.width), Double($0.size.height), $0.angle]
                }
                print("  " + values.map { String($0.bitPattern, radix: 16) }.joined(separator: " ") + (result.hasFrame ? " frame" : ""))
            }
        }
        FileHandle.standardError.write(String(format: "All previews %7.1f ms\n", total).data(using: .utf8)!)
    }
}
