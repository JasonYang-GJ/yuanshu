import CoreGraphics
import YuanshuCore

func runLayoutTests() -> Int {
    var passed = 0

    // Guide caption and arrow: on screen, clear of the target, pointing at it, wherever the target is
    do {
        let canvas = CGSize(width: 1440, height: 900)
        let screen = CGRect(origin: .zero, size: canvas)
        let bubble = CGSize(width: 260, height: 50)
        for x in stride(from: 0.0, through: 1400, by: 100) {
            for y in stride(from: 0.0, through: 860, by: 86) {
                let target = CGRect(x: x, y: y, width: 40, height: 40)
                let layout = OverlayGeometry.guideLayout(target: target, bubbleSize: bubble, canvas: canvas)
                assertEqual(screen.contains(layout.bubble), true, "caption on screen for \(target)")
                assertEqual(layout.bubble.intersects(target), false, "caption clear of \(target)")
                let toStart = hypot(layout.arrowStart.x - target.midX, layout.arrowStart.y - target.midY)
                let toEnd = hypot(layout.arrowEnd.x - target.midX, layout.arrowEnd.y - target.midY)
                assertEqual(toEnd < toStart, true, "arrow points at \(target)")
                assertEqual(screen.contains(OverlayGeometry.intentBubble(cursor: target.origin, size: bubble, canvas: canvas)), true, "intent on screen")
            }
        }
        passed += 1
    }

    // Island: grows from its docked side, snaps when close to an edge, never leaves the screen
    do {
        let area = IslandPlacement.Area(bounds: CGRect(x: 0, y: 0, width: 1440, height: 870), notchX: 720)
        let compact = CGSize(width: 128, height: 32), expanded = CGSize(width: 440, height: 130)
        func drop(_ x: CGFloat, _ y: CGFloat) -> IslandPlacement {
            .snapped(CGRect(origin: CGPoint(x: x, y: y), size: compact), in: area)
        }
        let home = IslandPlacement.belowNotch(in: area)
        assertEqual(home.frame(for: compact, in: area).maxY, home.frame(for: expanded, in: area).maxY, "top edge stays put")
        assertEqual(home.frame(for: expanded, in: area).midX, 720, "centered under the notch")
        assertEqual(drop(620, 820), home, "dropped near the notch")
        assertEqual(drop(20, 400).frame(for: expanded, in: area).minX, 0, "left edge")
        assertEqual(drop(1300, 400).frame(for: expanded, in: area).maxX, 1440, "right edge")
        let free = drop(600, 400)
        assertEqual(free.edge, .free, "stays where it was dropped")
        assertEqual(free.frame(for: compact, in: area), CGRect(x: 600, y: 400, width: 128, height: 32), "unchanged position")
        assertEqual(area.bounds.contains(drop(1200, 40).frame(for: expanded, in: area)), true, "expansion stays on screen")
        passed += 1
    }
    return passed
}
