import CoreGraphics
import Foundation
import VersaillesCore

/// Pure coordinate conversion for accessibility geometry.
///
/// AX already reports positions and sizes in global points with the origin at the top-left of the
/// primary display, the same coordinate convention used by the portable contracts and CGEvent.
enum AccessibilityGeometry {
    static func point(from cgPoint: CGPoint) -> Point? {
        guard cgPoint.x.isFinite, cgPoint.y.isFinite else { return nil }
        return Point(x: cgPoint.x, y: cgPoint.y)
    }

    static func size(from cgSize: CGSize) -> Size? {
        guard cgSize.width.isFinite,
              cgSize.height.isFinite,
              cgSize.width > 0,
              cgSize.height > 0 else {
            return nil
        }
        return Size(width: cgSize.width, height: cgSize.height)
    }

    static func rect(position: CGPoint, size: CGSize) -> Rect? {
        guard let origin = point(from: position), let convertedSize = self.size(from: size) else {
            return nil
        }
        return Rect(origin: origin, size: convertedSize)
    }
}
