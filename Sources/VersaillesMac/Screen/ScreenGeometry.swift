import CoreGraphics
import Foundation
import VersaillesCore

/// Pure conversions between CoreGraphics display geometry and the portable Versailles geometry.
enum ScreenCoordinateConverter {
    /// Converts a CoreGraphics rectangle in global points to a portable rectangle.
    ///
    /// `CGDisplayBounds` and ScreenCaptureKit display frames use the same top-left-based global
    /// display coordinate space consumed by AX and CGEvent. Invalid or empty rectangles return nil.
    static func rect(from cgRect: CGRect) -> Rect? {
        guard cgRect.origin.x.isFinite,
              cgRect.origin.y.isFinite,
              cgRect.width.isFinite,
              cgRect.height.isFinite,
              !cgRect.isNull,
              !cgRect.isEmpty,
              cgRect.width > 0,
              cgRect.height > 0 else {
            return nil
        }
        return Rect(
            x: cgRect.origin.x,
            y: cgRect.origin.y,
            width: cgRect.width,
            height: cgRect.height
        )
    }

    /// Chooses the authoritative CoreGraphics display bounds when available, falling back to
    /// the frame reported by ScreenCaptureKit and then to a width/height rectangle.
    static func displayRect(
        cgBounds: CGRect,
        screenCaptureKitFrame: CGRect,
        widthPoints: Int,
        heightPoints: Int
    ) -> Rect? {
        if let rect = rect(from: cgBounds) { return rect }
        if let rect = rect(from: screenCaptureKitFrame) { return rect }
        guard widthPoints > 0, heightPoints > 0 else { return nil }
        return Rect(x: 0, y: 0, width: Double(widthPoints), height: Double(heightPoints))
    }
}
