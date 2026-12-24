import AppKit
import Combine
import SwiftUI
import YuanshuCore

@MainActor
final class OverlayWindowController {
    private var window: NSWindow?
    private let model = OverlayModel()
    private var displayBounds: CGRect?

    /// Shows, moves or hides the annotation the orchestrator asks for.
    func update(cue: OverlayCue?) {
        guard let cue else {
            hide()
            return
        }
        let isNewScene = model.scene == .hidden || cue.displayBounds != displayBounds
        show(on: cue.displayBounds)
        let origin = displayBounds?.origin ?? .zero
        let target = cue.rectInCGCoords?.offsetBy(dx: -origin.x, dy: -origin.y)
        let point = cue.pointInCGCoords.map { CGPoint(x: $0.x - origin.x, y: $0.y - origin.y) }

        model.caption = cue.caption
        model.isHighRisk = cue.isHighRiskPause
        model.isThinking = false
        if cue.style == .highlight {
            model.scene = .guide
            model.target = target ?? point.map { CGRect(x: $0.x - 22, y: $0.y - 22, width: 44, height: 44) }
            return
        }
        if isNewScene { model.cursor = Self.mouseLocation(from: origin) }
        model.scene = .execute
        model.target = target
        if let point {
            withAnimation(.easeInOut(duration: Double(TaskOrchestrator.cursorGlideMilliseconds) / 1000)) {
                model.cursor = point
            }
        }
    }

    /// Keeps the takeover hint and the cursor visible between actions. They first appear with the
    /// first action: until then the task may turn out to be a question.
    func update(phase: OrchestratorPhase) {
        guard case .observing = phase, model.scene == .execute else { return }
        model.isThinking = true
        model.isHighRisk = false
        model.target = nil
        model.caption = ""
    }

    /// Follows the real cursor exactly, which matters along the path of a drag.
    func moveCursor(to point: CGPoint) {
        guard model.scene == .execute, let origin = displayBounds?.origin else { return }
        let local = CGPoint(x: point.x - origin.x, y: point.y - origin.y)
        if local != model.cursor { model.cursor = local }
    }

    func showPress() {
        model.lastPress = Date()
    }

    // MARK: - Window

    private func show(on bounds: CGRect?) {
        let window = window ?? makeWindow()
        self.window = window
        if let screen = Self.screen(for: bounds) {
            displayBounds = Self.displayID(of: screen).map(CGDisplayBounds)
            if window.frame != screen.frame { window.setFrame(screen.frame, display: true) }
        }
        guard !window.isVisible || model.scene == .hidden else { return }
        window.alphaValue = 0
        window.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            window.animator().alphaValue = 1
        }
    }

    private func hide() {
        guard model.scene != .hidden else { return }
        model.scene = .hidden
        window?.orderOut(nil)
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSScreen.main?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: OverlayCanvasView(model: model))
        hosting.sizingOptions = []
        window.contentView = hosting
        return window
    }

    private static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
    }

    /// Matches a CGDisplayBounds rect (top-left origin) to its NSScreen.
    private static func screen(for displayBounds: CGRect?) -> NSScreen? {
        NSScreen.screens.first { screen in
            displayBounds != nil && displayID(of: screen).map(CGDisplayBounds) == displayBounds
        } ?? NSScreen.screens.first
    }

    private static func mouseLocation(from origin: CGPoint) -> CGPoint {
        let mouse = CGEvent(source: nil)?.location ?? .zero
        return CGPoint(x: mouse.x - origin.x, y: mouse.y - origin.y)
    }
}

/// Everything in the overlay display's own coordinates, top-left origin.
@MainActor
final class OverlayModel: ObservableObject {
    enum Scene { case hidden, guide, execute }

    @Published var scene: Scene = .hidden
    @Published var target: CGRect?
    @Published var cursor: CGPoint = .zero
    @Published var caption = ""
    @Published var isThinking = false
    @Published var isHighRisk = false
    @Published var lastPress = Date.distantPast
}

struct OverlayCanvasView: View {
    @ObservedObject var model: OverlayModel
    private static let bannerZone: CGFloat = 80

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                switch model.scene {
                case .hidden:
                    EmptyView()
                case .guide:
                    if let target = model.target {
                        GuideAnnotation(target: target, caption: model.caption, canvas: geometry.size)
                    } else {
                        banner(model.caption, accent: .cyan)
                    }
                case .execute:
                    executeScene(canvas: geometry.size)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func executeScene(canvas: CGSize) -> some View {
        let accent: Color = model.isHighRisk ? .orange : .mint
        if let target = model.target {
            PulsingBorder(rect: target, accent: accent)
        }
        PressRipple(center: model.cursor, start: model.lastPress, accent: accent)
        VirtualCursor(accent: accent, isThinking: model.isThinking)
            // The arrow's tip, at the frame's top-left corner, is the exact click point.
            .offset(x: model.cursor.x, y: model.cursor.y)

        // While it thinks, the breathing cursor says enough.
        if !model.caption.isEmpty {
            let size = CaptionBubble.size(model.caption)
            let bubble = OverlayGeometry.intentBubble(
                cursor: model.cursor,
                size: size,
                // Keeps clear of the takeover hint along the bottom.
                canvas: CGSize(width: canvas.width, height: canvas.height - Self.bannerZone)
            )
            CaptionBubble(text: model.caption, accent: accent)
                .frame(width: size.width, height: size.height)
                .offset(x: bubble.minX, y: bubble.minY)
        }

        banner(model.isHighRisk ? "等你确认 · Esc 取消" : "Esc 或动鼠标即停", accent: accent)
    }

    private func banner(_ text: String, accent: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 13)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.black.opacity(0.78)))
            .overlay(Capsule().strokeBorder(accent.opacity(0.5), lineWidth: 1))
            .padding(.bottom, 36)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }
}

private struct GuideAnnotation: View {
    let target: CGRect
    let caption: String
    let canvas: CGSize

    var body: some View {
        let size = CaptionBubble.size(caption)
        let layout = OverlayGeometry.guideLayout(target: target, bubbleSize: size, canvas: canvas)
        PulsingBorder(rect: target, accent: .cyan)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: Pulse.isReduced)) { context in
            // The arrow nudges toward the target.
            let nudge = 6 * (1 - Pulse.value(at: context.date, period: 1.1))
            let (dx, dy) = (layout.arrowEnd.x - layout.arrowStart.x, layout.arrowEnd.y - layout.arrowStart.y)
            let length = max(hypot(dx, dy), 1)
            GuideArrow(
                start: layout.arrowStart,
                end: CGPoint(x: layout.arrowEnd.x - dx / length * nudge, y: layout.arrowEnd.y - dy / length * nudge)
            )
            .stroke(.cyan, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            .shadow(color: .black.opacity(0.45), radius: 3)
        }
        CaptionBubble(text: caption, accent: .cyan)
            .frame(width: size.width, height: size.height)
            .offset(x: layout.bubble.minX, y: layout.bubble.minY)
    }
}

private struct GuideArrow: Shape {
    let start: CGPoint
    let end: CGPoint

    func path(in _: CGRect) -> Path {
        let angle = atan2(end.y - start.y, end.x - start.x)
        let head: CGFloat = 14
        return Path { path in
            path.move(to: start)
            path.addLine(to: end)
            for side in [CGFloat.pi * 0.8, -CGFloat.pi * 0.8] {
                path.move(to: end)
                path.addLine(to: CGPoint(x: end.x + head * cos(angle + side), y: end.y + head * sin(angle + side)))
            }
        }
    }
}

private struct PulsingBorder: View {
    let rect: CGRect
    let accent: Color

    var body: some View {
        let width = max(28, rect.width + 8), height = max(28, rect.height + 8)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: Pulse.isReduced)) { context in
            let pulse = Pulse.value(at: context.date, period: 1.6)
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(accent.opacity(0.08 + 0.08 * pulse))
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(accent, lineWidth: 3)
                    .shadow(color: accent.opacity(0.4 + 0.5 * pulse), radius: 6 + 8 * pulse)
                // Halo that swells outwards and fades.
                RoundedRectangle(cornerRadius: 10 + 8 * pulse)
                    .stroke(accent.opacity(0.55 * (1 - pulse)), lineWidth: 2)
                    .padding(-10 * pulse)
            }
            .frame(width: width, height: height)
        }
        .frame(width: width, height: height)
        .offset(x: rect.midX - width / 2, y: rect.midY - height / 2)
    }
}

/// Translucent arrow whose tip sits at the view's top-left corner.
private struct VirtualCursor: View {
    let accent: Color
    let isThinking: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isThinking || Pulse.isReduced)) { context in
            CursorShape()
                .fill(accent.opacity(isThinking ? 0.35 + 0.35 * Pulse.value(at: context.date, period: 1.2) : 0.7))
                .overlay(CursorShape().stroke(.white, style: StrokeStyle(lineWidth: 2, lineJoin: .round)))
                .shadow(color: accent.opacity(0.7), radius: 8)
                .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
        }
        .frame(width: 22, height: 28)
    }
}

private struct CursorShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.88))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.34, y: rect.minY + rect.height * 0.66))
            path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.92, y: rect.minY + rect.height * 0.62))
            path.closeSubpath()
        }
    }
}

private struct PressRipple: View {
    let center: CGPoint
    let start: Date
    let accent: Color
    private static let duration = 0.45

    var body: some View {
        // A schedule that ends, so nothing redraws between clicks.
        TimelineView(.explicit((0...30).map { start.addingTimeInterval(Double($0) / 60) })) { context in
            let progress = context.date.timeIntervalSince(start) / Self.duration
            if progress >= 0, progress < 1 {
                Circle()
                    .stroke(accent.opacity(1 - progress), lineWidth: 3)
                    .frame(width: 12 + 44 * progress, height: 12 + 44 * progress)
                    .position(center)
            }
        }
    }
}

private struct CaptionBubble: View {
    let text: String
    let accent: Color
    private static let padding = CGSize(width: 13, height: 8)
    private static let maxTextSize = CGSize(width: 300, height: 54)

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(3)
            .padding(.horizontal, Self.padding.width)
            .padding(.vertical, Self.padding.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.84)))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(accent.opacity(0.8), lineWidth: 1))
    }

    /// Measured up front because the arrow and the edge flipping depend on it.
    static func size(_ text: String) -> CGSize {
        let bounds = (text as NSString).boundingRect(
            with: CGSize(width: maxTextSize.width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold)]
        )
        return CGSize(
            width: ceil(bounds.width) + padding.width * 2 + 4,
            height: min(ceil(bounds.height), maxTextSize.height) + padding.height * 2
        )
    }
}
