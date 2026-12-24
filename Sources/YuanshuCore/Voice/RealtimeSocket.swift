import Foundation

public struct RealtimeCloseInfo: Sendable, Equatable {
    /// Set when the server refused the WebSocket handshake.
    public let httpStatus: Int?
    public let closeCode: Int
    public let reason: String

    public init(httpStatus: Int? = nil, closeCode: Int = 0, reason: String = "") {
        self.httpStatus = httpStatus
        self.closeCode = closeCode
        self.reason = reason
    }

    /// Retrying cannot help: the key, the request or the account has to change first.
    public var isPermanent: Bool {
        if let httpStatus, (400..<500).contains(httpStatus) { return true }
        return closeCode == 1007
    }

    public func userMessage(vendor: RealtimeVendor) -> String {
        let lowered = reason.lowercased()
        if httpStatus == 401 || httpStatus == 403 || lowered.contains("api key") || lowered.contains("api_key") {
            return "\(vendor.displayName) 拒绝了 API Key，请在设置里检查 Key 是否有效、是否开通了语音模型。"
        }
        if httpStatus == 429 || lowered.contains("quota") {
            return "\(vendor.displayName) 的额度不足或请求过于频繁。"
        }
        if let httpStatus { return "\(vendor.displayName) 连接被拒绝（HTTP \(httpStatus)）。" }
        return reason.isEmpty ? "语音连接已断开。" : "语音连接已断开：\(reason.prefix(200))"
    }
}

public enum RealtimeSocketEvent: Sendable {
    case message(Data)
    /// Delivered once, and never after `close()`.
    case closed(RealtimeCloseInfo)
}

public protocol RealtimeSocket: AnyObject, Sendable {
    func open(_ request: URLRequest, onEvent: @escaping @Sendable (RealtimeSocketEvent) -> Void)
    /// Queues a text frame; frames go out in call order.
    func send(_ text: String)
    func close()
}

/// `@unchecked Sendable`: mutable state sits behind `lock`.
public final class URLSessionRealtimeSocket: RealtimeSocket, @unchecked Sendable {
    /// Ephemeral: the traffic carries audio and screenshots.
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        // Also applies to an open but quiet socket; `VoiceSession` has its own connect timeout.
        config.timeoutIntervalForRequest = 2 * 60 * 60
        return URLSession(configuration: config)
    }()

    private let lock = NSLock()
    private var task: URLSessionWebSocketTask?
    private var onEvent: (@Sendable (RealtimeSocketEvent) -> Void)?

    public init() {}

    public func open(_ request: URLRequest, onEvent: @escaping @Sendable (RealtimeSocketEvent) -> Void) {
        let task = Self.session.webSocketTask(with: request)
        // The 1 MiB default is too small for long audio deltas.
        task.maximumMessageSize = 16 << 20
        lock.withLock {
            self.task = task
            self.onEvent = onEvent
        }
        task.resume()
        receiveNext(on: task)
    }

    public func send(_ text: String) {
        guard let task = lock.withLock({ task }) else { return }
        // A failed send also ends `receive`, which reports it.
        task.send(.string(text)) { _ in }
    }

    public func close() {
        let task = lock.withLock {
            onEvent = nil
            defer { self.task = nil }
            return self.task
        }
        task?.cancel(with: .normalClosure, reason: nil)
    }

    private func receiveNext(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.string(let text)):
                deliver(.message(Data(text.utf8)))
                receiveNext(on: task)
            case .success(.data(let data)):
                deliver(.message(data))
                receiveNext(on: task)
            case .success:
                receiveNext(on: task)
            case .failure(let error):
                finish(task, error: error)
            }
        }
    }

    private func finish(_ task: URLSessionWebSocketTask, error: any Error) {
        let status = (task.response as? HTTPURLResponse)?.statusCode
        let reason = task.closeReason.flatMap { String(data: $0, encoding: .utf8) }
        let handler = lock.withLock {
            defer { onEvent = nil }
            return onEvent
        }
        handler?(.closed(RealtimeCloseInfo(
            httpStatus: status == 101 ? nil : status,
            closeCode: task.closeCode.rawValue,
            reason: reason ?? error.localizedDescription
        )))
    }

    private func deliver(_ event: RealtimeSocketEvent) {
        lock.withLock { onEvent }?(event)
    }
}
