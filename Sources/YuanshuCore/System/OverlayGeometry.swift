import CoreGraphics

/// Layout for the full-screen overlay. All values are local to one display, top-left origin.
public enum OverlayGeometry {
    public struct GuideLayout: Sendable, Equatable {
        public let bubble: CGRect
        public let arrowStart: CGPoint
        public let arrowEnd: CGPoint
    }

    /// Puts the caption beside the target, on the first side with room, and an arrow between them.
    public static func guideLayout(
        target: CGRect,
        bubbleSize: CGSize,
        canvas: CGSize,
        arrowLength: CGFloat = 54,
        margin: CGFloat = 12
    ) -> GuideLayout {
        let usable = CGRect(origin: .zero, size: canvas).insetBy(dx: margin, dy: margin)
        // The arrow stops short of the pulsing border.
        let gap: CGFloat = 12
        let offset = gap + arrowLength
        let (w, h) = (bubbleSize.width, bubbleSize.height)

        let roomBelow = usable.maxY - target.maxY
        let roomAbove = target.minY - usable.minY
        let roomRight = usable.maxX - target.maxX
        let roomLeft = target.minX - usable.minX

        let isVertical = max(roomBelow, roomAbove) >= offset + h || max(roomRight, roomLeft) < offset + w
        if isVertical {
            let below = roomBelow >= offset + h || roomBelow >= roomAbove
            let y = below ? target.maxY + offset : target.minY - offset - h
            let bubble = clamp(CGRect(x: target.midX - w / 2, y: y, width: w, height: h), to: usable)
            let startX = min(max(target.midX, bubble.minX + 16), bubble.maxX - 16)
            return GuideLayout(
                bubble: bubble,
                arrowStart: CGPoint(x: startX, y: below ? bubble.minY : bubble.maxY),
                arrowEnd: CGPoint(x: target.midX, y: below ? target.maxY + gap : target.minY - gap)
            )
        }
        let right = roomRight >= offset + w
        let x = right ? target.maxX + offset : target.minX - offset - w
        let bubble = clamp(CGRect(x: x, y: target.midY - h / 2, width: w, height: h), to: usable)
        return GuideLayout(
            bubble: bubble,
            arrowStart: CGPoint(x: right ? bubble.minX : bubble.maxX, y: bubble.midY),
            arrowEnd: CGPoint(x: right ? target.maxX + gap : target.minX - gap, y: target.midY)
        )
    }

    /// Intent bubble below and to the right of the cursor, flipped near the edges.
    public static func intentBubble(cursor: CGPoint, size: CGSize, canvas: CGSize, margin: CGFloat = 12) -> CGRect {
        var x = cursor.x + 22
        var y = cursor.y + 24
        if x + size.width > canvas.width - margin { x = cursor.x - 14 - size.width }
        if y + size.height > canvas.height - margin { y = cursor.y - 14 - size.height }
        return clamp(
            CGRect(origin: CGPoint(x: x, y: y), size: size),
            to: CGRect(origin: .zero, size: canvas).insetBy(dx: margin, dy: margin)
        )
    }

    public struct NoteLayout: Sendable, Equatable {
        /// Room for the longest text.
        public let frame: CGRect
        /// Which edges the text sticks to, so that it grows away from the pointer.
        public let growsLeft: Bool
        public let growsUp: Bool
    }

    /// Where written answers go: beside the mouse pointer, on the side with room. AppKit
    /// coordinates (bottom-left origin).
    public static func noteLayout(pointer: CGPoint, maxSize: CGSize, area: CGRect, gap: CGFloat = 22) -> NoteLayout {
        let growsLeft = pointer.x + gap + maxSize.width > area.maxX
        let growsUp = pointer.y - gap - maxSize.height < area.minY
        let frame = CGRect(
            x: growsLeft ? pointer.x - gap - maxSize.width : pointer.x + gap,
            y: growsUp ? pointer.y + gap : pointer.y - gap - maxSize.height,
            width: maxSize.width,
            height: maxSize.height
        )
        return NoteLayout(frame: clamp(frame, to: area), growsLeft: growsLeft, growsUp: growsUp)
    }

    static func clamp(_ rect: CGRect, to bounds: CGRect) -> CGRect {
        CGRect(
            x: max(bounds.minX, min(rect.minX, bounds.maxX - rect.width)),
            y: max(bounds.minY, min(rect.minY, bounds.maxY - rect.height)),
            width: rect.width,
            height: rect.height
        )
    }
}

/// Where the island lives, independent of its current size. AppKit coordinates (bottom-left origin).
public struct IslandPlacement: Sendable, Equatable {
    public enum Edge: Sendable, Equatable {
        case top, left, right, free
    }

    /// The part of a screen the island may use.
    public struct Area: Sendable, Equatable {
        public let bounds: CGRect
        /// Center of the notch, which differs from the middle of `bounds` when the Dock is on a side.
        public let notchX: CGFloat

        public init(bounds: CGRect, notchX: CGFloat) {
            self.bounds = bounds
            self.notchX = notchX
        }
    }

    public let edge: Edge
    /// Top of the island, and the side that stays put when it grows: left, right, or the center.
    private let anchor: CGPoint

    public static func belowNotch(in area: Area) -> IslandPlacement {
        IslandPlacement(edge: .top, anchor: CGPoint(x: area.notchX, y: area.bounds.maxY))
    }

    /// Placement for wherever the user dropped the island, pulled to an edge when close to one.
    public static func snapped(_ frame: CGRect, in area: Area, distance: CGFloat = 36) -> IslandPlacement {
        let bounds = area.bounds
        if bounds.maxY - frame.maxY < distance {
            let isNearNotch = abs(frame.midX - area.notchX) < 90
            return IslandPlacement(edge: .top, anchor: CGPoint(x: isNearNotch ? area.notchX : frame.midX, y: bounds.maxY))
        }
        if frame.minX - bounds.minX < distance {
            return IslandPlacement(edge: .left, anchor: CGPoint(x: bounds.minX, y: frame.maxY))
        }
        if bounds.maxX - frame.maxX < distance {
            return IslandPlacement(edge: .right, anchor: CGPoint(x: bounds.maxX, y: frame.maxY))
        }
        return IslandPlacement(edge: .free, anchor: CGPoint(x: frame.midX, y: frame.maxY))
    }

    public func frame(for size: CGSize, in area: Area) -> CGRect {
        let x: CGFloat = switch edge {
        case .left: anchor.x
        case .right: anchor.x - size.width
        case .top, .free: anchor.x - size.width / 2
        }
        let frame = CGRect(x: x, y: anchor.y - size.height, width: size.width, height: size.height)
        return OverlayGeometry.clamp(frame, to: area.bounds)
    }
}
