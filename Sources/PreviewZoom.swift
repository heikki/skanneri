import SwiftUI

extension PreviewCanvas {
    /// The zoom of the preview. A scale of 1 fits the whole bed in the view.
    /// The offset moves the zoomed bed in the view, in view points.
    /// It is a class because the monitor of the scroll wheel keeps a reference to it.
    @Observable final class ZoomState {
        var scale: CGFloat = 1
        var offset: CGSize = .zero
        @ObservationIgnored var pinchStart: CGFloat?
        /// The size of the view and the place of the pointer, for the scroll wheel.
        @ObservationIgnored var viewSize: CGSize = .zero
        @ObservationIgnored var pointer: CGPoint?
        @ObservationIgnored var monitor: Any?

        static let range: ClosedRange<CGFloat> = 1...8

        /// The frame of the bed in the view at this zoom.
        func frame(fitted: CGRect) -> CGRect {
            let width = fitted.width * scale, height = fitted.height * scale
            return CGRect(x: fitted.midX - width / 2 + offset.width, y: fitted.midY - height / 2 + offset.height,
                          width: width, height: height)
        }

        /// Sets a new scale and keeps the bed point under the anchor in place.
        func zoom(to newScale: CGFloat, at anchor: CGPoint, fitted: CGRect) {
            let old = frame(fitted: fitted)
            let target = min(max(newScale, Self.range.lowerBound), Self.range.upperBound)
            let ratio = target / scale
            let originX = anchor.x - (anchor.x - old.minX) * ratio
            let originY = anchor.y - (anchor.y - old.minY) * ratio
            scale = target
            offset = CGSize(width: originX + fitted.width * target / 2 - fitted.midX,
                            height: originY + fitted.height * target / 2 - fitted.midY)
            clamp(fitted: fitted)
        }

        /// Moves the zoomed bed. The bed cannot leave the view.
        func pan(by delta: CGSize, fitted: CGRect) {
            offset = CGSize(width: offset.width + delta.width, height: offset.height + delta.height)
            clamp(fitted: fitted)
        }

        func reset() {
            scale = 1
            offset = .zero
        }

        private func clamp(fitted: CGRect) {
            let limitX = max(0, (fitted.width * scale - viewSize.width) / 2 + 12)
            let limitY = max(0, (fitted.height * scale - viewSize.height) / 2 + 12)
            offset = CGSize(width: min(max(offset.width, -limitX), limitX), height: min(max(offset.height, -limitY), limitY))
            if scale == 1 { offset = .zero }
        }
    }
}
