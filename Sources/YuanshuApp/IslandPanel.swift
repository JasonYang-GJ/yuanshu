import AppKit
import Combine
import SwiftUI
import YuanshuCore

/// Borderless panels refuse keyboard focus by default, which would leave the input field unusable.
final class IslandPanel: NSPanel {
    var onCancel: (() -> Void)?
    var onResignKey: (() -> Void)?
    var onCapsuleClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    /// Left part of the window that is one click-or-drag target; the buttons beyond it are ordinary.
    var capsuleWidth: CGFloat = 0
    private var capsulePress: NSEvent?

    override var canBecomeKey: Bool { true }

    /// Esc while typing.
    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown where event.locationInWindow.x < capsuleWidth:
            capsulePress = event
        case .leftMouseDragged where capsulePress != nil:
            guard let press = capsulePress,
                  hypot(event.locationInWindow.x - press.locationInWindow.x,
                        event.locationInWindow.y - press.locationInWindow.y) > 3 else { return }
            capsulePress = nil
            performDrag(with: press)
        case .leftMouseUp where capsulePress != nil:
            capsulePress = nil
            onCapsuleClick?()
        case .rightMouseDown where capsuleWidth > 0:
            onRightClick?(event)
        default:
            super.sendEvent(event)
        }
    }
}

@MainActor
final class IslandPanelController {
    let panel: IslandPanel
    private let state: AppState
    /// App that was in front when the island took the keyboard.
    private var previousApp: NSRunningApplication?
    /// nil until the user drags the island: it then stays below the notch of the main screen.
    private var placement: IslandPlacement?
    private var screen: NSScreen?
    private var targetFrame: CGRect = .zero
    private var animations = 0
    private var dragWatcher: Task<Void, Never>?
    private var subscriptions: Set<AnyCancellable> = []

    init(state: AppState, menu: @escaping () -> NSMenu?) {
        self.state = state
        let panel = IslandPanel(
            contentRect: CGRect(origin: .zero, size: IslandLayout.size(for: state)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        // The island is dark in either system theme, so its controls must be too.
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.isMovableByWindowBackground = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        // Buttons work without taking the keyboard away from the user's app; only the text field does.
        panel.becomesKeyOnlyIfNeeded = true
        self.panel = panel

        let hosting = NSHostingView(rootView: IslandView(state: state))
        // The controller sizes the window; the content only fills it.
        hosting.sizingOptions = []
        panel.contentView = hosting

        panel.onCancel = { [weak self] in self?.releaseFocus() }
        panel.onCapsuleClick = { [weak state] in state?.toggleVoice() }
        panel.onRightClick = { [weak panel] event in
            guard let view = panel?.contentView, let menu = menu() else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: view)
        }
        panel.onResignKey = { [weak self] in
            // Clicking elsewhere puts the island away, unless something is typed already.
            guard let state = self?.state, state.inputText.isEmpty else { return }
            state.isInputOpen = false
        }

        layout(animated: false)
        state.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.layout(animated: true) }
            .store(in: &subscriptions)
        let center = NotificationCenter.default
        center.publisher(for: NSWindow.didMoveNotification, object: panel)
            .sink { [weak self] _ in self?.panelMoved() }
            .store(in: &subscriptions)
        center.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.screensChanged() }
            .store(in: &subscriptions)
    }

    // MARK: - Size and position

    private func layout(animated: Bool) {
        let size = IslandLayout.size(for: state)
        panel.capsuleWidth = state.showsCard ? 0 : size.width - (state.isBusy ? IslandLayout.stopWidth : 0)
        guard let area = Self.area(of: screen ?? NSScreen.main) else { return }
        // Mid-drag the window server owns the position.
        guard dragWatcher == nil else { return }
        let frame = (placement ?? .belowNotch(in: area)).frame(for: size, in: area)
        guard frame != targetFrame else { return }
        targetFrame = frame

        guard animated, !Pulse.isReduced else {
            animations += 1
            panel.setFrame(frame, display: true)
            animations -= 1
            panel.invalidateShadow()
            return
        }
        animations += 1
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.34
            // Fast start, long soft landing.
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            panel.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                self?.animations -= 1
                self?.panel.invalidateShadow()
            }
        }
    }

    private func panelMoved() {
        guard animations == 0, dragWatcher == nil else { return }
        dragWatcher = Task { [weak self] in
            // A window-server drag swallows the mouse-up event, so watch the button instead.
            while NSEvent.pressedMouseButtons & 1 != 0 {
                try? await Task.sleep(for: .milliseconds(50))
            }
            self?.dragEnded()
        }
    }

    private func dragEnded() {
        dragWatcher = nil
        let frame = panel.frame
        let center = CGPoint(x: frame.midX, y: frame.midY)
        screen = NSScreen.screens.first { $0.frame.contains(center) } ?? panel.screen ?? NSScreen.main
        if let area = Self.area(of: screen) { placement = .snapped(frame, in: area) }
        targetFrame = frame
        layout(animated: true)
    }

    private func screensChanged() {
        if let current = screen, !NSScreen.screens.contains(current) {
            screen = nil
            placement = nil
        }
        targetFrame = .zero
        layout(animated: false)
    }

    private static func area(of screen: NSScreen?) -> IslandPlacement.Area? {
        guard let screen = screen ?? NSScreen.screens.first else { return nil }
        var bounds = screen.visibleFrame
        // With an auto-hiding menu bar the visible frame reaches behind the notch.
        bounds.size.height = min(bounds.maxY, screen.frame.maxY - screen.safeAreaInsets.top) - bounds.minY
        return IslandPlacement.Area(bounds: bounds.insetBy(dx: 6, dy: 6), notchX: screen.frame.midX)
    }

    // MARK: - Visibility and focus

    func show() {
        panel.orderFrontRegardless()
    }

    func toggleVisibility() {
        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            show()
        }
    }

    /// Hotkey behaviour: summon and focus the input, or give the keyboard back if already focused.
    func toggleFocus() {
        if panel.isVisible, panel.isKeyWindow {
            releaseFocus()
        } else {
            focusInput()
        }
    }

    func focusInput() {
        previousApp = Self.userApp()
        state.isInputOpen = true
        panel.orderFrontRegardless()
        panel.makeKey()
        focusField(attempts: 20)
    }

    /// SwiftUI adds the field a moment after `isInputOpen` changes. No field is shown while a
    /// high-risk confirmation is pending.
    private func focusField(attempts: Int) {
        panel.contentView?.layoutSubtreeIfNeeded()
        if let field = panel.contentView.flatMap(Self.firstTextField) {
            panel.makeFirstResponder(field)
        } else if attempts > 0, state.isInputOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in
                self?.focusField(attempts: attempts - 1)
            }
        }
    }

    /// Hands the keyboard back to the user's app while keeping the island on screen.
    func releaseFocus() {
        state.isInputOpen = false
        panel.makeFirstResponder(nil)
        if panel.isKeyWindow {
            // The panel never activates our app, so ordering it out returns key status to the
            // window that had it before.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
        // Launching us or opening settings makes our own app active; keystrokes would then go
        // nowhere, so hand activation back as well.
        if NSApp.isActive, let app = previousApp ?? Self.userApp(), !app.isTerminated {
            NSApp.yieldActivation(to: app)
            app.activate(from: .current)
        }
        previousApp = nil
    }

    /// The app the user is working in. We are an accessory app without a menu bar, so even while
    /// we are active the menu bar still belongs to that app.
    private static func userApp() -> NSRunningApplication? {
        [NSWorkspace.shared.frontmostApplication, NSWorkspace.shared.menuBarOwningApplication]
            .lazy
            .compactMap { $0 }
            .first { $0.processIdentifier != getpid() }
    }

    /// Lets the AI's clicks reach whatever is underneath the island.
    func setClickThrough(_ enabled: Bool) {
        panel.ignoresMouseEvents = enabled
    }

    private static func firstTextField(in view: NSView) -> NSTextField? {
        if let field = view as? NSTextField, field.isEditable { return field }
        return view.subviews.lazy.compactMap(firstTextField).first
    }
}
