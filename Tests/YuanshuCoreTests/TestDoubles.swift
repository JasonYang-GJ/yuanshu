import CoreGraphics
import Foundation
import YuanshuCore

/// Scripted HTTP server. With no response queued it hangs, so cancellation can be observed.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private struct State {
        var responses: [String] = []
        var status = 200
        /// Used up first, one per request; `status` applies afterwards.
        var statuses: [Int] = []
        var bodies: [JSONValue] = []
        var stoppedAt: ContinuousClock.Instant?
        var finished = false
    }

    nonisolated(unsafe) private static var state = State()
    private static let lock = NSLock()

    static func reset(responses: [String], status: Int = 200, statuses: [Int] = []) {
        lock.withLock { state = State(responses: responses, status: status, statuses: statuses) }
    }

    static var bodies: [JSONValue] { lock.withLock { state.bodies } }
    static var stoppedAt: ContinuousClock.Instant? { lock.withLock { state.stoppedAt } }

    static func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body = Self.readBody(of: request)
        let response: String? = Self.lock.withLock {
            if let json = try? JSONDecoder().decode(JSONValue.self, from: body) { Self.state.bodies.append(json) }
            Self.state.finished = false
            return Self.state.responses.isEmpty ? nil : Self.state.responses.removeFirst()
        }
        guard let response, let url = request.url,
              let http = HTTPURLResponse(url: url, statusCode: Self.lock.withLock({ Self.state.statuses.isEmpty ? Self.state.status : Self.state.statuses.removeFirst() }), httpVersion: nil, headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.utf8))
        client?.urlProtocolDidFinishLoading(self)
        Self.lock.withLock { Self.state.finished = true }
    }

    override func stopLoading() {
        Self.lock.withLock {
            if !Self.state.finished { Self.state.stoppedAt = .now }
        }
    }

    private static func readBody(of request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while case let count = stream.read(&chunk, maxLength: chunk.count), count > 0 {
            data.append(chunk, count: count)
        }
        return data
    }
}

let testFrame = CapturedFrame(
    jpegData: Data([0xFF, 0xD8]),
    imageWidth: 1280,
    imageHeight: 800,
    displayBounds: CGRect(x: 1000, y: 0, width: 2560, height: 1600),
    capturedAt: Date()
)

actor FakeFrameSession: FrameSession {
    private(set) var stopped = false
    private(set) var regions: [NormalizedRect] = []

    func latestFrame() async throws -> CapturedFrame { testFrame }
    func captureRegion(_ region: NormalizedRect) async throws -> CapturedFrame {
        regions.append(region)
        return testFrame
    }
    func stop() async { stopped = true }
}

struct FakeCapturer: FrameSessionFactory {
    let session: FakeFrameSession
    func beginSession() -> any FrameSession { session }
}

@MainActor
final class FakeInput: DesktopInputControlling {
    var onSyntheticCursorMove: ((CGPoint) -> Void)?
    var cursorLocation = CGPoint(x: 1100, y: 50)
    var log: [String] = []
    var releases = 0
    var clipboard = "剪贴板里的字"

    private func describe(_ point: CGPoint) -> String { "\(Int(point.x)),\(Int(point.y))" }

    func move(to point: CGPoint) throws { log.append("move \(describe(point))") }
    func click(at point: CGPoint, clickCount: Int, button: PointerButton, modifiers: [String]) throws {
        log.append("click \(button) x\(clickCount) \(describe(point)) \(modifiers.joined())".trimmingCharacters(in: .whitespaces))
    }
    func drag(from start: CGPoint, to end: CGPoint, modifiers: [String]) async throws {
        log.append("drag \(describe(start))->\(describe(end))")
    }
    func mouseDown(at point: CGPoint) throws { log.append("down \(describe(point))") }
    func mouseUp(at point: CGPoint) throws { log.append("up \(describe(point))") }
    func scroll(deltaX: Int, deltaY: Int, at point: CGPoint?, modifiers: [String]) throws {
        log.append("scroll \(deltaX),\(deltaY)")
    }
    func typeText(_ text: String) throws { log.append("type \(text)") }
    func pressKeys(_ keys: [String], repeatCount: Int) throws {
        guard KeyCombo(keys) != nil else { throw InputControlError.unsupportedKeys(keys) }
        log.append("key \(keys.joined(separator: "+")) x\(repeatCount)")
    }
    func holdKeys(_ keys: [String], for duration: Duration) async throws { log.append("hold \(keys.joined())") }
    var missingApps: Set<String> = []
    /// Bundle ID reported for whatever is opened.
    var openedBundleID: String?
    var onOpen: (() -> Void)?
    func openApp(named appName: String) throws -> String? {
        guard !missingApps.contains(appName) else { throw InputControlError.appNotFound(appName) }
        onOpen?()
        log.append("open \(appName)")
        return openedBundleID
    }
    func openURL(_ address: String, browser: String?) throws -> String? {
        log.append("url \(address)")
        return openedBundleID
    }
    func writeClipboard(_ text: String) throws {
        clipboard = text
        log.append("copy \(text)")
    }
    func readClipboard() throws -> String {
        log.append("read clipboard")
        return clipboard
    }
    func releaseHeldInputs() { releases += 1 }
}

struct FakeInspector: InterfaceInspecting {
    var label: String?
    var bundleID = "com.apple.finder"

    func snapshot() async -> InterfaceSnapshot? {
        InterfaceSnapshot(appName: "访达", bundleID: bundleID, windowTitle: "文稿", controls: [
            InterfaceControl(role: .button, label: "新建文件夹", rect: CGRect(x: 1200, y: 100, width: 80, height: 40))
        ])
    }
    func control(at point: CGPoint) async -> InterfaceControl? {
        label.map { InterfaceControl(role: .button, label: $0, rect: CGRect(origin: point, size: CGSize(width: 20, height: 20))) }
    }
    func focus() async -> InterfaceFocus { InterfaceFocus(bundleID: bundleID, isSecureField: false) }
}
