import AppKit
import SwiftUI
import YuanshuCore

/// Types answers onto the desktop beside the mouse pointer. Clicks go straight through.
@MainActor
final class DesktopNoteController {
    static let maxSize = CGSize(width: 440, height: 340)

    private let model = DesktopNoteModel()
    private var window: NSPanel?
    private var typing: Task<Void, Never>?
    private var isFading = false
    private var escMonitor: Any?

    func show(_ note: DesktopNote?) {
        guard let note else {
            hide()
            return
        }
        let isShowing = window?.isVisible == true && !isFading
        guard note.text != model.text.full || !isShowing else { return }
        let isNew = model.text.update(note.text)
        model.isProblem = note.isProblem
        if isNew || !isShowing { place() }
        if Pulse.isReduced { model.text.finish() }
        type()
    }

    private func type() {
        typing?.cancel()
        typing = Task { [weak self] in
            let frame = 1.0 / 30
            while let self, !Task.isCancelled, !model.text.isDone {
                model.text.advance(by: frame)
                try? await Task.sleep(for: .seconds(frame))
            }
            guard let time = self?.model.text.readingTime else { return }
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            self?.fadeOut()
        }
    }

    private func place() {
        let window = window ?? makeWindow()
        self.window = window
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) } ?? NSScreen.main
        guard let area = screen?.visibleFrame.insetBy(dx: 12, dy: 12) else { return }
        let layout = OverlayGeometry.noteLayout(pointer: pointer, maxSize: Self.maxSize, area: area)
        model.alignment = Alignment(
            horizontal: layout.growsLeft ? .trailing : .leading,
            vertical: layout.growsUp ? .bottom : .top
        )
        window.setFrame(layout.frame, display: true)
        escMonitor = escMonitor ?? NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.hide() }
        }
        isFading = false
        // Replaces a fade-out that may still be running.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            window.animator().alphaValue = 1
        }
        window.orderFrontRegardless()
    }

    private func hide() {
        typing?.cancel()
        isFading = false
        window?.orderOut(nil)
        if let escMonitor { NSEvent.removeMonitor(escMonitor) }
        escMonitor = nil
    }

    private func fadeOut() {
        isFading = true
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.3
            window?.animator().alphaValue = 0
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                // Something new may have been written in the meantime.
                if self?.isFading == true { self?.hide() }
            }
        }
    }

    private func makeWindow() -> NSPanel {
        let window = NSPanel(
            contentRect: CGRect(origin: .zero, size: Self.maxSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.backgroundColor = .clear
        window.isOpaque = false
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.level = .screenSaver
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: DesktopNoteView(model: model))
        hosting.sizingOptions = []
        window.contentView = hosting
        return window
    }
}

@MainActor
final class DesktopNoteModel: ObservableObject {
    @Published var text = TypedText()
    @Published var isProblem = false
    @Published var alignment = Alignment.topLeading
}

struct DesktopNoteView: View {
    @ObservedObject var model: DesktopNoteModel

    var body: some View {
        let accent: Color = model.isProblem ? .orange : .cyan
        // A full-width space keeps the card from collapsing before the first character.
        (Text(model.text.shown.isEmpty ? "\u{200B}" : model.text.shown)
            + Text(model.text.isDone ? "" : "▍").foregroundColor(accent))
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.white)
            .lineSpacing(4)
            .lineLimit(11)
            // Text that is still arriving is read at its end.
            .truncationMode(.head)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 15)
            .padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.74)))
            .overlay(alignment: .leading) {
                if model.isProblem { Capsule().fill(accent).frame(width: 3).padding(.vertical, 12).padding(.leading, 5) }
            }
            .shadow(color: .black.opacity(0.3), radius: 8, y: 2)
            .padding(10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.alignment)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.text.full)
    }
}
