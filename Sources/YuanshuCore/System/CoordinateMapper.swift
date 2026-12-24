import CoreGraphics
import Foundation

/// Pure coordinate conversion between normalized 0...1000 model coordinates,
/// compressed image coordinates, and macOS global screen points (top-left origin for CGEvent).
public struct DisplayCoordinateMapper: Sendable, Equatable {
    /// Display bounds in macOS global logical point space (CGDisplayBounds: top-left origin).
    public let displayBounds: CGRect

    public init(displayBounds: CGRect) {
        self.displayBounds = displayBounds
    }

    public func toScreenPoint(normalized: NormalizedPoint) -> CGPoint {
        let clampedX = min(max(normalized.x, 0.0), 1000.0) / 1000.0
        let clampedY = min(max(normalized.y, 0.0), 1000.0) / 1000.0
        return CGPoint(
            x: displayBounds.origin.x + clampedX * displayBounds.width,
            y: displayBounds.origin.y + clampedY * displayBounds.height
        )
    }

    public func toScreenRect(normalized: NormalizedRect) -> CGRect {
        let x1 = min(max(normalized.x, 0.0), 1000.0) / 1000.0
        let y1 = min(max(normalized.y, 0.0), 1000.0) / 1000.0
        let x2 = min(max(normalized.x + normalized.width, 0.0), 1000.0) / 1000.0
        let y2 = min(max(normalized.y + normalized.height, 0.0), 1000.0) / 1000.0
        return CGRect(
            x: displayBounds.origin.x + x1 * displayBounds.width,
            y: displayBounds.origin.y + y1 * displayBounds.height,
            width: max(0.0, (x2 - x1) * displayBounds.width),
            height: max(0.0, (y2 - y1) * displayBounds.height)
        )
    }

    /// Converts image-pixel coordinates (e.g., from Claude/OpenAI pixel-space tools)
    /// into macOS global logical points.
    public func toScreenPoint(imagePixelX: Double, imagePixelY: Double, imageWidth: Double, imageHeight: Double) -> CGPoint {
        guard imageWidth > 0, imageHeight > 0 else { return displayBounds.origin }
        let nx = (imagePixelX / imageWidth) * 1000.0
        let ny = (imagePixelY / imageHeight) * 1000.0
        return toScreenPoint(normalized: NormalizedPoint(x: nx, y: ny))
    }

    /// Inverse of `toScreenPoint(normalized:)`, without clamping.
    public func toNormalizedPoint(screen point: CGPoint) -> NormalizedPoint {
        guard displayBounds.width > 0, displayBounds.height > 0 else { return NormalizedPoint(x: 0, y: 0) }
        return NormalizedPoint(
            x: Double((point.x - displayBounds.minX) / displayBounds.width) * 1000.0,
            y: Double((point.y - displayBounds.minY) / displayBounds.height) * 1000.0
        )
    }

    /// Inverse of `toScreenRect(normalized:)`, without clamping.
    public func toNormalizedRect(screen rect: CGRect) -> NormalizedRect {
        let origin = toNormalizedPoint(screen: rect.origin)
        let corner = toNormalizedPoint(screen: CGPoint(x: rect.maxX, y: rect.maxY))
        return NormalizedRect(x: origin.x, y: origin.y, width: corner.x - origin.x, height: corner.y - origin.y)
    }

    /// Converts a top-left-origin CGEvent rect into AppKit bottom-left-origin coordinates
    /// for SwiftUI/NSWindow drawing on the primary display.
    public static func cgRectToAppKitRect(_ cgRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryScreenHeight - cgRect.origin.y - cgRect.height,
            width: cgRect.width,
            height: cgRect.height
        )
    }
}
