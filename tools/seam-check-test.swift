import CoreGraphics
import Foundation

/// Tests the check for glitch lines on a made-up image with sharp detail.
/// A clean image must give no line. A copy with two rows moved sideways must give one line at those rows.
@main
struct SeamCheckTest {
    static var failures = 0

    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            failures += 1
            print("FAIL: \(message)")
        }
    }

    static func main() {
        let width = 2048
        let height = 1600
        // Soft shapes and sharp edges at random places, as in a photo. A fixed seed keeps the test the same.
        var seed: UInt64 = 42
        func random() -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Double(seed >> 11) / Double(1 << 53)
        }
        var pixels = [UInt8](repeating: 0, count: width * height)
        var shapes: [(x: Double, y: Double, r: Double, v: Double)] = []
        for _ in 0..<400 { shapes.append((random() * Double(width), random() * Double(height), 10 + random() * 80, random())) }
        for y in 0..<height {
            for x in 0..<width {
                var value = 0.5 + 0.2 * sin(Double(x) / 97) * cos(Double(y) / 131)
                for shape in shapes where abs(Double(x) - shape.x) < shape.r && abs(Double(y) - shape.y) < shape.r {
                    let distance = hypot(Double(x) - shape.x, Double(y) - shape.y)
                    if distance < shape.r { value = 0.15 + 0.7 * shape.v }
                }
                pixels[y * width + x] = UInt8(max(0, min(255, value * 255)))
            }
        }
        // A light blur, because a scan is never fully sharp.
        var soft = pixels
        for y in 1..<(height - 1) {
            for x in 1..<(width - 1) {
                var sum = 0
                for dy in -1...1 { for dx in -1...1 { sum += Int(pixels[(y + dy) * width + x + dx]) } }
                soft[y * width + x] = UInt8(sum / 9)
            }
        }

        let clean = SeamCheck.find(gray: soft, width: width, height: height, regions: nil, angles: [0])
        check(clean.isEmpty, "the clean image gives lines: \(clean)")

        var glitch = soft
        let row = 900
        for y in row..<(row + 2) {
            for x in 0..<width { glitch[y * width + x] = soft[y * width + max(0, x - 4)] }
        }
        let found = SeamCheck.find(gray: glitch, width: width, height: height, regions: nil, angles: [0])
        check(found.count == 1, "the glitch gives \(found.count) lines: \(found)")
        if let seam = found.first {
            check(abs(seam.row - row) <= 2, "the line is at row \(seam.row), not near \(row)")
        }

        // A region that leaves out the line must give no line.
        let away = SeamCheck.find(gray: glitch, width: width, height: height,
                                  regions: [CGRect(x: 0, y: 0, width: width, height: 800)], angles: [0])
        check(away.isEmpty, "a region without the line gives lines: \(away)")

        print(failures == 0 ? "seam-check-test: all passed" : "seam-check-test: \(failures) failed")
        exit(failures == 0 ? 0 : 1)
    }
}
