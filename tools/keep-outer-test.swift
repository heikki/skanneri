import CoreGraphics
import Foundation

/// Tests the filter of the rough boxes with made-up boxes.
/// Expected: "group 4" (a box around three photos gives way to them), and "soldier 1" (a window and a door stay inside the photo).
/// Usage: tools/run.sh keep-outer-test
@main
enum KeepOuterTest {
    static func main() {
        func box(_ x: Double, _ y: Double, _ width: Double, _ height: Double) -> CropBox {
            CropBox(center: CGPoint(x: x, y: y), size: CGSize(width: width, height: height), angle: 0)
        }
        func describe(_ boxes: [CropBox]) -> [String] {
            boxes.map { "\(Int($0.center.x)),\(Int($0.center.y)) \(Int($0.size.width))x\(Int($0.size.height))" }
        }
        // A box around three photos, the three photos, and a framed photo with its picture box.
        let group = box(7000, 7000, 4800, 10500)
        let photos = [box(7000, 3450, 4400, 3200), box(7000, 7000, 4300, 3100), box(7000, 10550, 4400, 2750)]
        let framed = box(2100, 4600, 3100, 4300)
        let picture = box(2100, 4500, 2500, 3500)
        let result = AutoCrop.keepOuter([group] + photos + [framed, picture, photos[0]])
        print("group", result.count, describe(result))
        // A photo of a man in front of a house: Vision finds a window and a door inside it.
        let soldier = box(2400, 10300, 3600, 4800)
        let window = box(1900, 9100, 1700, 1450)
        let door = box(3300, 10300, 1250, 1400)
        let parts = AutoCrop.keepOuter([soldier, window, door, soldier])
        print("soldier", parts.count, describe(parts))
    }
}
