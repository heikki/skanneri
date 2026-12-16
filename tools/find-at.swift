import CoreGraphics
import Foundation
import ImageIO

/// Finds the photo at a point, as a double click on the preview does, and prints its box.
/// Usage: tools/run.sh find-at <preview.jpg> <x> <y>. The point is in 1/1200 inch. The box is at the paper edge.
/// With --score it clicks five points in each true photo of tools/detect-truth.txt.
/// The other true photos count as found. It prints the clicks that found the photo within 2 mm and within 5 mm.
/// With --refit-score it moves, turns and resizes each true box a little, as a box that the user placed roughly,
/// and double clicks in it. It prints the boxes that the fit brought back within 2 mm and within 5 mm.
@main
enum FindAt {
    static func main() async throws {
        let arguments = CommandLine.arguments
        if arguments[1] == "--score" {
            try await score(Array(arguments.dropFirst(2)))
            return
        }
        if arguments[1] == "--refit-score" {
            try await refitScore(Array(arguments.dropFirst(2)))
            return
        }
        let image = load(arguments[1])
        let point = CGPoint(x: Double(arguments[2])!, y: Double(arguments[3])!)
        let others = try await AutoCrop.detect(in: image, margin: CropMargin.paperEdge).filter { !AutoCrop.contains($0, point) }
        let start = Date()
        guard let box = try await AutoCrop.detect(at: point, in: image, margin: CropMargin.paperEdge, avoiding: others) else {
            print("no photo")
            return
        }
        print(String(format: "%5.0f %5.0f  %5.0f x %5.0f  %5.2f°  %.0f ms", box.center.x, box.center.y, box.size.width, box.size.height,
                     box.angle, Date().timeIntervalSince(start) * 1000))
    }

    static func load(_ path: String) -> CGImage {
        let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil)!
        return CGImageSourceCreateImageAtIndex(source, 0, nil)!
    }

    static func score(_ paths: [String]) async throws {
        let truth = try Truth.readTruth("tools/detect-truth.txt")
        let unitsPerMM = Double(Bed.unitsPerInch) / 25.4
        var total = (clicks: 0, close: 0, near: 0)
        for path in paths {
            let name = (path as NSString).lastPathComponent
            guard let photos = truth[name] else { continue }
            let image = load(path)
            var line = (clicks: 0, close: 0, near: 0)
            for photo in photos {
                let others = photos.filter { $0.center != photo.center }
                for (u, v) in [(0.0, 0.0), (-0.3, -0.3), (0.3, -0.3), (0.3, 0.3), (-0.3, 0.3)] {
                    let radians = photo.angle * .pi / 180
                    let x = u * photo.size.width
                    let y = v * photo.size.height
                    let point = CGPoint(x: photo.center.x + x * cos(radians) - y * sin(radians),
                                        y: photo.center.y + x * sin(radians) + y * cos(radians))
                    line.clicks += 1
                    let found = try await AutoCrop.detect(at: point, in: image, margin: CropMargin.paperEdge, avoiding: others)
                    let error = found.map { Truth.error($0, photo) / unitsPerMM } ?? .infinity
                    if error <= 2 { line.close += 1 }
                    if error <= 5 { line.near += 1 }
                    if error > 2, ProcessInfo.processInfo.environment["VERBOSE"] != nil {
                        print(String(format: "    photo %5.0f %5.0f click %5.0f %5.0f  error %.1f mm", photo.center.x, photo.center.y,
                                     point.x, point.y, error))
                    }
                }
            }
            print(name.padding(toLength: 24, withPad: " ", startingAt: 0)
                  + String(format: "%3d clicks  %3d within 2 mm  %3d within 5 mm", line.clicks, line.close, line.near))
            total.clicks += line.clicks
            total.close += line.close
            total.near += line.near
        }
        print("total".padding(toLength: 24, withPad: " ", startingAt: 0)
              + String(format: "%3d clicks  %3d within 2 mm  %3d within 5 mm", total.clicks, total.close, total.near))
    }

    static func refitScore(_ paths: [String]) async throws {
        let truth = try Truth.readTruth("tools/detect-truth.txt")
        let unitsPerMM = Double(Bed.unitsPerInch) / 25.4
        // Changes of a true box: growth on each side in mm, turn in degrees, shift in mm.
        let changes: [(grow: Double, turn: Double, dx: Double, dy: Double)] = [
            (4, 0, 0, 0), (-3, 0, 0, 0), (0, 2, 0, 0), (0, 0, 3, -3), (3, -1.5, -2, 2), (6, 3, 4, 4)]
        var total = (boxes: 0, close: 0, near: 0)
        for path in paths {
            let name = (path as NSString).lastPathComponent
            guard let photos = truth[name] else { continue }
            let image = load(path)
            var line = (boxes: 0, close: 0, near: 0)
            for photo in photos {
                let others = photos.filter { $0.center != photo.center }
                for change in changes {
                    var rough = photo
                    rough.size = photo.size.grown(by: change.grow * unitsPerMM)
                    rough.angle += change.turn
                    rough.center.x += change.dx * unitsPerMM
                    rough.center.y += change.dy * unitsPerMM
                    line.boxes += 1
                    let found = try await AutoCrop.refit(rough, at: rough.center, in: image, margin: CropMargin.paperEdge, avoiding: others)
                    let error = found.map { Truth.error($0, photo) / unitsPerMM } ?? .infinity
                    if error <= 2 { line.close += 1 }
                    if error <= 5 { line.near += 1 }
                    if error > 2, ProcessInfo.processInfo.environment["VERBOSE"] != nil {
                        print(String(format: "    photo %5.0f %5.0f change %.0f %.1f° %.0f %.0f  error %.1f mm", photo.center.x, photo.center.y,
                                     change.grow, change.turn, change.dx, change.dy, error))
                    }
                }
            }
            print(name.padding(toLength: 24, withPad: " ", startingAt: 0)
                  + String(format: "%3d boxes  %3d within 2 mm  %3d within 5 mm", line.boxes, line.close, line.near))
            total.boxes += line.boxes
            total.close += line.close
            total.near += line.near
        }
        print("total".padding(toLength: 24, withPad: " ", startingAt: 0)
              + String(format: "%3d boxes  %3d within 2 mm  %3d within 5 mm", total.boxes, total.close, total.near))
    }
}
