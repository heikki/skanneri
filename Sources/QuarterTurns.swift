import CoreGraphics

/// How the user sees the bed: turned clockwise by a number of quarter turns.
/// The crop boxes stay in bed coordinates. Only the view and the saved files turn.
struct QuarterTurns: Equatable {
    /// 0, 1, 2 or 3 quarter turns clockwise.
    var count: Int

    init(_ count: Int) {
        self.count = (count % 4 + 4) % 4
    }

    var degrees: Double { Double(count * 90) }
    var swapsAxes: Bool { count % 2 == 1 }

    /// The size of the bed as the user sees it, in 1/1200 inch.
    var displaySize: CGSize {
        swapsAxes
            ? CGSize(width: Bed.height, height: Bed.width)
            : CGSize(width: Bed.width, height: Bed.height)
    }

    /// Changes a bed point to the point that the user sees, both in 1/1200 inch.
    func toDisplay(_ point: CGPoint) -> CGPoint {
        let width = CGFloat(Bed.width)
        let height = CGFloat(Bed.height)
        switch count {
        case 1: return CGPoint(x: height - point.y, y: point.x)
        case 2: return CGPoint(x: width - point.x, y: height - point.y)
        case 3: return CGPoint(x: point.y, y: width - point.x)
        default: return point
        }
    }

    /// Changes a point that the user sees back to a bed point.
    func toBed(_ point: CGPoint) -> CGPoint {
        let width = CGFloat(Bed.width)
        let height = CGFloat(Bed.height)
        switch count {
        case 1: return CGPoint(x: point.y, y: height - point.x)
        case 2: return CGPoint(x: width - point.x, y: height - point.y)
        case 3: return CGPoint(x: width - point.y, y: point.x)
        default: return point
        }
    }

    /// Turns an image clockwise by the same quarter turns.
    func rotate(_ image: CGImage) -> CGImage? {
        guard count != 0 else { return image }
        let width = image.width
        let height = image.height
        let outWidth = swapsAxes ? height : width
        let outHeight = swapsAxes ? width : height
        let gray = image.colorSpace?.model == .monochrome
        guard let context = CGContext(
            data: nil, width: outWidth, height: outHeight, bitsPerComponent: 8, bytesPerRow: 0,
            space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.translateBy(x: Double(outWidth) / 2, y: Double(outHeight) / 2)
        // The context has y up, so a negative angle turns the image clockwise.
        context.rotate(by: -Double(count) * .pi / 2)
        context.draw(image, in: CGRect(x: -Double(width) / 2, y: -Double(height) / 2, width: Double(width), height: Double(height)))
        return context.makeImage()
    }
}
