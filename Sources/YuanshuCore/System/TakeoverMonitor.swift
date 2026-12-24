import AppKit
import CoreGraphics
import Foundation

public enum TakeoverReason: Sendable, Equatable {
    case escapeKey
    case physicalMouseMove
}

/// Skydive-style Human-in-the-Loop monitor:
/// Instantly triggers cancellation when the user presses Escape or physically moves the mouse
/// beyond `mouseMoveThreshold` points away from the AI's last synthetic cursor target.
@MainActor
public final class TakeoverMonitor {
    public let mouseMoveThreshold: CGFloat
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var lastSyntheticPoint: CGPoint?
    private var lastSyntheticTimestamp: Date = .distantPast
    private var onTakeover: ((TakeoverReason) -> Void)?

    /// While true only Esc takes over. Set during confirmations, where the user has to
    /// move the mouse to reach the island's buttons.
    public var ignoresMouseMovement = false {
        didSet {
            guard oldValue, !ignoresMouseMovement else { return }
            // Measure from where the user left the cursor, not from the AI's last target.
            recordSyntheticCursorMove(to: CGEvent(source: nil)?.location ?? .zero)
        }
    }

    public init(mouseMoveThreshold: CGFloat = 45.0) {
        self.mouseMoveThreshold = mouseMoveThreshold
    }

    /// Mouse movement only counts once the assistant has started acting: before that there is nothing
    /// to take over, and people move the mouse while they wait for an answer.
    public var watchesMouse: Bool { lastSyntheticPoint != nil }

    public func beginWatchingMouse() {
        guard !watchesMouse else { return }
        recordSyntheticCursorMove(to: CGEvent(source: nil)?.location ?? .zero)
    }

    public func recordSyntheticCursorMove(to point: CGPoint) {
        lastSyntheticPoint = point
        lastSyntheticTimestamp = Date()
    }

    public func start(onTakeover: @escaping @MainActor (TakeoverReason) -> Void) {
        stop()
        self.onTakeover = onTakeover

        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor [weak self] in
                    self?.trigger(.escapeKey)
                }
            }
        }

        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, !self.ignoresMouseMovement else { return }
                let current = CGEvent(source: nil)?.location ?? .zero
                // Ignore events within 120ms of AI's own synthetic move if near the target point.
                if let expected = self.lastSyntheticPoint,
                   Date().timeIntervalSince(self.lastSyntheticTimestamp) < 0.15 {
                    let dist = hypot(current.x - expected.x, current.y - expected.y)
                    if dist < self.mouseMoveThreshold {
                        return
                    }
                }
                if let expected = self.lastSyntheticPoint {
                    let dist = hypot(current.x - expected.x, current.y - expected.y)
                    if dist >= self.mouseMoveThreshold {
                        self.trigger(.physicalMouseMove)
                    }
                }
            }
        }
    }

    public func stop() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
        ignoresMouseMovement = false
        lastSyntheticPoint = nil
        onTakeover = nil
    }

    private func trigger(_ reason: TakeoverReason) {
        let handler = onTakeover
        stop()
        handler?(reason)
    }
}
