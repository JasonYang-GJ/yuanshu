import AppKit
import CoreGraphics
import Foundation

public struct DisplayDescriptor: Sendable, Equatable {
    public let id: CGDirectDisplayID
    /// CGDisplayBounds：全局逻辑点坐标，左上角原点。
    public let bounds: CGRect

    public init(id: CGDirectDisplayID, bounds: CGRect) {
        self.id = id
        self.bounds = bounds
    }
}

/// Decides which display a task should look at: the one showing the frontmost app's
/// top window, else the one under the cursor, else the main display.
public enum ActiveDisplayResolver {
    public static func currentDisplayID() -> CGDirectDisplayID {
        let mainID = CGMainDisplayID()
        return pickDisplay(
            frontWindowBounds: frontmostWindowBounds(),
            cursor: CGEvent(source: nil)?.location,
            displays: activeDisplays(),
            mainDisplayID: mainID
        ) ?? mainID
    }

    /// Pure selection logic, separated from system queries so it can be unit tested.
    public static func pickDisplay(
        frontWindowBounds: CGRect?,
        cursor: CGPoint?,
        displays: [DisplayDescriptor],
        mainDisplayID: CGDirectDisplayID
    ) -> CGDirectDisplayID? {
        if let window = frontWindowBounds {
            let best = displays
                .map { (id: $0.id, area: overlapArea($0.bounds, window)) }
                .max { $0.area < $1.area }
            if let best, best.area > 0 {
                return best.id
            }
        }
        if let cursor, let hit = displays.first(where: { $0.bounds.contains(cursor) }) {
            return hit.id
        }
        return displays.first { $0.id == mainDisplayID }?.id ?? displays.first?.id
    }

    public static func activeDisplays() -> [DisplayDescriptor] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        return ids.prefix(Int(count)).map { DisplayDescriptor(id: $0, bounds: CGDisplayBounds($0)) }
    }

    private static func frontmostWindowBounds() -> CGRect? {
        guard let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != getpid() else { return nil }
        // Window list is ordered front to back; layer 0 is the normal window level.
        return OnScreenWindow.list().first { $0.ownerPID == app.processIdentifier && $0.layer == 0 }?.bounds
    }

    private static func overlapArea(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let overlap = a.intersection(b)
        return overlap.isNull ? 0 : overlap.width * overlap.height
    }
}

/// Minimal view of the window server's front-to-back window list (bounds and owner only).
struct OnScreenWindow {
    let ownerPID: pid_t
    let layer: Int
    let bounds: CGRect

    static func list() -> [OnScreenWindow] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let raw = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        return raw.compactMap { info in
            guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict),
                  ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0 else { return nil }
            return OnScreenWindow(ownerPID: pid, layer: layer, bounds: bounds)
        }
    }
}
