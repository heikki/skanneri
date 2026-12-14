import CoreGraphics
import Foundation

/// The checked photo boxes of the previews in testdata, and the error of a found box.
/// The tools score, find-at and draw-truth use it. tools/run.sh adds this file to their sources.
enum Truth {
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
