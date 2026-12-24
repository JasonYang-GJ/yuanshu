import AppKit
import CoreGraphics
import Foundation

public enum InputControlError: Error, LocalizedError {
    case accessibilityDenied
    case missingCoordinates
    case appNotFound(String, suggestions: [String] = [])
    case blockedURL(String)
    case openFailed(String)
    case clipboardEmpty
    case clipboardConcealed
    case unsupportedKeys([String])

    public var errorDescription: String? {
        switch self {
        case .accessibilityDenied:
            return "未授予「辅助功能」权限，请在系统设置 → 隐私与安全性 → 辅助功能中允许元枢。"
        case .missingCoordinates:
            return "动作缺少目标坐标。"
        case .appNotFound(let name, let suggestions):
            let hint = suggestions.isEmpty ? "" : "。名称相近的应用：\(suggestions.joined(separator: "、"))"
            return "未在本机找到应用：\(name)\(hint)"
        case .blockedURL(let url):
            return "只允许打开 http:// 或 https:// 网址：\(url.prefix(120))"
        case .openFailed(let url):
            return "浏览器没能打开网址：\(url.prefix(120))"
        case .clipboardEmpty:
            return "剪贴板里没有文字。"
        case .clipboardConcealed:
            return "剪贴板里是密码管理器标记的保密内容，不能读取。"
        case .unsupportedKeys(let keys):
            return "无法识别的按键：\(keys.joined(separator: "+"))"
        }
    }
}

public enum PointerButton: Sendable, Equatable {
    case left, right, middle
}

/// What the orchestrator needs from an input backend; lets tests run without posting real events.
@MainActor
public protocol DesktopInputControlling: AnyObject {
    var onSyntheticCursorMove: ((CGPoint) -> Void)? { get set }
    var cursorLocation: CGPoint { get }

    func move(to point: CGPoint) throws
    func click(at point: CGPoint, clickCount: Int, button: PointerButton, modifiers: [String]) throws
    func drag(from start: CGPoint, to end: CGPoint, modifiers: [String]) async throws
    func mouseDown(at point: CGPoint) throws
    func mouseUp(at point: CGPoint) throws
    func scroll(deltaX: Int, deltaY: Int, at point: CGPoint?, modifiers: [String]) throws
    func typeText(_ text: String) throws
    func pressKeys(_ keys: [String], repeatCount: Int) throws
    func holdKeys(_ keys: [String], for duration: Duration) async throws
    /// Both return the bundle ID of the app that will come to the front, when it is known.
    func openApp(named appName: String) throws -> String?
    /// `browser` nil means the default one.
    func openURL(_ address: String, browser: String?) throws -> String?
    func writeClipboard(_ text: String) throws
    func readClipboard() throws -> String
    /// Lets go of a mouse button left pressed by `mouseDown`. Safe to call at any time.
    func releaseHeldInputs()
}

/// Low-latency macOS native input executor powered by CoreGraphics CGEvent + NSWorkspace.
@MainActor
public final class InputController: DesktopInputControlling {
    /// Called immediately before synthetic cursor moves so TakeoverMonitor ignores AI's own motion.
    public var onSyntheticCursorMove: ((CGPoint) -> Void)?

    private var isLeftButtonHeld = false
    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var cursorLocation: CGPoint {
        CGEvent(source: nil)?.location ?? .zero
    }

    public func move(to point: CGPoint) throws {
        try requireAccessibility()
        postMouse(isLeftButtonHeld ? .leftMouseDragged : .mouseMoved, at: point)
    }

    public func click(
        at point: CGPoint,
        clickCount: Int = 1,
        button: PointerButton = .left,
        modifiers: [String] = []
    ) throws {
        try requireAccessibility()
        let flags = KeyCombo.flags(for: modifiers)
        let (down, up, cgButton): (CGEventType, CGEventType, CGMouseButton) = switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }

        postMouse(.mouseMoved, at: point, button: cgButton)
        for count in 1...max(1, min(clickCount, 3)) {
            postMouse(down, at: point, button: cgButton, flags: flags, clickState: count)
            postMouse(up, at: point, button: cgButton, flags: flags, clickState: count)
        }
    }

    public func drag(from start: CGPoint, to end: CGPoint, modifiers: [String] = []) async throws {
        try requireAccessibility()
        let flags = KeyCombo.flags(for: modifiers)

        postMouse(.mouseMoved, at: start)
        try await Task.sleep(for: .milliseconds(30))
        postMouse(.leftMouseDown, at: start, flags: flags, clickState: 1)
        isLeftButtonHeld = true
        var current = start
        // Always release, even when the task is cancelled halfway through.
        defer {
            if isLeftButtonHeld {
                postMouse(.leftMouseUp, at: current, flags: flags, clickState: 1)
                isLeftButtonHeld = false
            }
        }

        // Many apps only start a drag after a short press and need intermediate points.
        try await Task.sleep(for: .milliseconds(80))
        for point in Self.dragPath(from: start, to: end) {
            try Task.checkCancellation()
            current = point
            postMouse(.leftMouseDragged, at: point, flags: flags)
            try await Task.sleep(for: .milliseconds(8))
        }
        try await Task.sleep(for: .milliseconds(80))
    }

    /// Eased points from `start` (exclusive) to `end` (inclusive).
    public static func dragPath(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
        let distance = hypot(end.x - start.x, end.y - start.y)
        let steps = max(8, min(60, Int(distance / 12)))
        return (1...steps).map { step in
            let t = CGFloat(step) / CGFloat(steps)
            let eased = t * t * (3 - 2 * t)
            return CGPoint(x: start.x + (end.x - start.x) * eased, y: start.y + (end.y - start.y) * eased)
        }
    }

    public func mouseDown(at point: CGPoint) throws {
        try requireAccessibility()
        guard !isLeftButtonHeld else { return }
        postMouse(.leftMouseDown, at: point, clickState: 1)
        isLeftButtonHeld = true
    }

    public func mouseUp(at point: CGPoint) throws {
        try requireAccessibility()
        guard isLeftButtonHeld else { return }
        postMouse(.leftMouseUp, at: point, clickState: 1)
        isLeftButtonHeld = false
    }

    public func releaseHeldInputs() {
        guard isLeftButtonHeld else { return }
        postMouse(.leftMouseUp, at: cursorLocation, clickState: 1)
        isLeftButtonHeld = false
    }

    public func scroll(deltaX: Int = 0, deltaY: Int, at point: CGPoint?, modifiers: [String] = []) throws {
        try requireAccessibility()
        if let point {
            try move(to: point)
        }
        if let event = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: Int32(clamping: deltaY),
            wheel2: Int32(clamping: deltaX),
            wheel3: 0
        ) {
            event.flags = KeyCombo.flags(for: modifiers)
            event.post(tap: .cghidEventTap)
        }
    }

    public func typeText(_ text: String) throws {
        try requireAccessibility()
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return }

        // Chunked Unicode typing works reliably for Chinese & ASCII without clobbering user clipboard.
        let chunkSize = 20
        var idx = 0
        while idx < utf16.count {
            var end = min(idx + chunkSize, utf16.count)
            // Never split a surrogate pair (emoji, rare Han characters) across two events.
            if end < utf16.count, UTF16.isLeadSurrogate(utf16[end - 1]) { end -= 1 }
            var slice = Array(utf16[idx..<end])
            if let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) {
                // Without this, a modifier from a preceding shortcut can leak into the text.
                down.flags = []
                up.flags = []
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
            idx = end
        }
    }

    public func pressKeys(_ keys: [String], repeatCount: Int = 1) throws {
        try requireAccessibility()
        let combo = try parse(keys)
        for _ in 0..<max(1, min(repeatCount, 100)) {
            for code in combo.virtualKeyCodes {
                postKey(code, down: true, flags: combo.flags)
                postKey(code, down: false, flags: combo.flags)
            }
        }
    }

    public func holdKeys(_ keys: [String], for duration: Duration) async throws {
        try requireAccessibility()
        let combo = try parse(keys)
        for code in combo.virtualKeyCodes { postKey(code, down: true, flags: combo.flags) }
        defer {
            for code in combo.virtualKeyCodes.reversed() { postKey(code, down: false, flags: combo.flags) }
        }
        try await Task.sleep(for: duration)
    }

    public func openApp(named appName: String) throws -> String? {
        let trimmed = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        let catalog = AppCatalog()
        if let app = catalog.find(trimmed) { return launch(app) }

        // Launch Services also knows apps outside the standard folders.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-a", trimmed]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw InputControlError.appNotFound(trimmed)
        }
        guard process.terminationStatus == 0 else {
            if WebsiteCatalog.find(trimmed) == nil, let app = catalog.findMisheard(trimmed) { return launch(app) }
            throw InputControlError.appNotFound(trimmed, suggestions: catalog.suggestions(for: trimmed))
        }
        return nil
    }

    private func launch(_ app: URL) -> String? {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: app, configuration: config)
        return Bundle(url: app)?.bundleIdentifier
    }

    public func openURL(_ address: String, browser: String? = nil) throws -> String? {
        guard let url = WebLink.parse(address) else { throw InputControlError.blockedURL(address) }
        // Only an app that says it opens web pages gets the address.
        if let app = browser.flatMap(AppCatalog().find), let id = Bundle(url: app)?.bundleIdentifier,
           NSWorkspace.shared.urlsForApplications(toOpen: url).contains(where: { Bundle(url: $0)?.bundleIdentifier == id }) {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: config)
            return id
        }
        guard NSWorkspace.shared.open(url) else { throw InputControlError.openFailed(address) }
        return NSWorkspace.shared.urlForApplication(toOpen: url).flatMap { Bundle(url: $0)?.bundleIdentifier }
    }

    // MARK: - Clipboard

    /// Set by password managers on anything that must not be recorded (nspasteboard.org).
    private static let concealedTypes: [NSPasteboard.PasteboardType] = [
        .init("org.nspasteboard.ConcealedType"), .init("com.agilebits.onepassword")
    ]

    public func writeClipboard(_ text: String) throws {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    public func readClipboard() throws -> String {
        let types = pasteboard.types ?? []
        guard !Self.concealedTypes.contains(where: types.contains) else { throw InputControlError.clipboardConcealed }
        guard let text = pasteboard.string(forType: .string), !text.isEmpty else { throw InputControlError.clipboardEmpty }
        return text
    }

    // MARK: - Event helpers

    private func parse(_ keys: [String]) throws -> KeyCombo {
        guard let combo = KeyCombo(keys), !combo.keys.isEmpty else {
            throw InputControlError.unsupportedKeys(keys)
        }
        return combo
    }

    private func postKey(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
        guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else { return }
        event.flags = flags
        event.post(tap: .cghidEventTap)
    }

    private func postMouse(
        _ type: CGEventType,
        at point: CGPoint,
        button: CGMouseButton = .left,
        flags: CGEventFlags = [],
        clickState: Int = 0
    ) {
        onSyntheticCursorMove?(point)
        guard let event = CGEvent(
            mouseEventSource: nil,
            mouseType: type,
            mouseCursorPosition: point,
            mouseButton: button
        ) else { return }
        event.flags = flags
        if clickState > 0 {
            event.setIntegerValueField(.mouseEventClickState, value: Int64(clickState))
        }
        event.post(tap: .cghidEventTap)
    }

    private func requireAccessibility() throws {
        guard AXIsProcessTrusted() else {
            throw InputControlError.accessibilityDenied
        }
    }
}
