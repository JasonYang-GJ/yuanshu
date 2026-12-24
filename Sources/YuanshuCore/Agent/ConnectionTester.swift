import CoreGraphics
import Foundation

public struct ConnectionReport: Sendable, Equatable {
    public let succeeded: Bool
    public let message: String

    public init(succeeded: Bool, message: String) {
        self.succeeded = succeeded
        self.message = message
    }
}

/// Tries the user's settings the way a real task or conversation would use them.
public enum ConnectionTester {
    /// Sends one tiny request with an image, because every task needs a model that can see.
    public static func testPlanner(
        config: ProviderConfiguration,
        apiKey: String,
        session: URLSession = PlannerHTTP.session
    ) async -> ConnectionReport {
        guard !apiKey.isEmpty else { return failure("请先填写 \(config.provider.displayName) 的 API Key。") }
        guard let url = URL(string: config.endpoint), url.host != nil else {
            return failure("API 地址无效：\(config.endpoint)")
        }

        let image = sampleJPEG().base64EncodedString()
        let prompt: JSONValue = ["type": "text", "text": "回复 OK"]
        let body: JSONValue
        let headers: [String: String]
        if config.provider == .claude {
            body = [
                "model": .string(config.model),
                "max_tokens": 16,
                "messages": [["role": "user", "content": [
                    ["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": .string(image)]],
                    prompt
                ]]]
            ]
            headers = ["x-api-key": apiKey, "anthropic-version": "2026-10-21"]
        } else {
            body = [
                "model": .string(config.model),
                "max_tokens": 16,
                "messages": [["role": "user", "content": [
                    ["type": "image_url", "image_url": ["url": .string("data:image/jpeg;base64,\(image)")]],
                    prompt
                ]]]
            ]
            headers = ["Authorization": "Bearer \(apiKey)"]
        }

        let start = ContinuousClock.now
        do {
            _ = try await PlannerHTTP.post(body.encoded(), to: url, headers: headers, timeout: 20, retryDelays: [], session: session)
            return success("连接成功：\(config.model) 可用", since: start)
        } catch {
            return failure(userMessage(for: error, config: config, apiKey: apiKey))
        }
    }

    /// Opens a real session with the real setup, then hangs up without sending any audio.
    public static func testVoice(
        configuration: VoiceConfiguration,
        apiKey: String,
        timeout: Duration = .seconds(12),
        makeSocket: @Sendable () -> any RealtimeSocket = { URLSessionRealtimeSocket() }
    ) async -> ConnectionReport {
        let vendor = configuration.vendor
        guard !apiKey.isEmpty else { return failure("请先填写 \(vendor.provider.displayName) 的 API Key。") }

        let wire = configuration.makeWire()
        let request: URLRequest
        do {
            request = try wire.request(apiKey: apiKey)
        } catch {
            return failure(error.localizedDescription)
        }

        let (events, sink) = AsyncStream<RealtimeSocketEvent>.makeStream()
        let socket = makeSocket()
        defer { socket.close() }
        let timer = Task {
            try? await Task.sleep(for: timeout)
            sink.finish()
        }
        defer { timer.cancel() }

        func sendSetup() {
            let setup = wire.setupMessage(RealtimeSetup(
                instructions: VoiceSession.instructions(for: configuration.replyStyle),
                tools: VoiceSession.tools,
                replyStyle: configuration.replyStyle
            ))
            if let data = try? setup.encoded() { socket.send(String(decoding: data, as: UTF8.self)) }
        }

        let start = ContinuousClock.now
        socket.open(request) { sink.yield($0) }
        if wire.sendsSetupImmediately { sendSetup() }
        for await event in events {
            switch event {
            case .closed(let info):
                return failure(redact(info.userMessage(vendor: vendor), apiKey))
            case .message(let data):
                guard let message = try? JSONDecoder().decode(JSONValue.self, from: data) else { continue }
                if wire.isGreeting(message) { sendSetup() }
                for decoded in wire.decode(message) {
                    if decoded == .ready { return success("连接成功：\(configuration.model) 可用", since: start) }
                    if case .error(let text) = decoded {
                        return failure(redact(RealtimeCloseInfo(reason: text).userMessage(vendor: vendor), apiKey))
                    }
                }
            }
        }
        return failure("连接 \(vendor.displayName) 超时，请检查网络、代理或自定义地址。")
    }

    // MARK: - Messages

    static func userMessage(for error: any Error, config: ProviderConfiguration, apiKey: String) -> String {
        redact(describe(error, config: config), apiKey)
    }

    private static func describe(_ error: any Error, config: ProviderConfiguration) -> String {
        let name = config.provider.displayName
        switch error {
        case ProviderError.httpError(let status, let body):
            let detail = serverMessage(in: body)
            // Gemini answers 400 for a bad key.
            let blamesKey = detail.lowercased().contains("api key")
            switch status {
            case 400 where blamesKey: return "\(name) 拒绝了 API Key，请检查 Key 是否正确、是否有权限。"
            case 401, 403: return "\(name) 拒绝了 API Key，请检查 Key 是否正确、是否有权限。"
            case 404: return "找不到模型或地址，请检查模型名称「\(config.model)」和 API Endpoint。"
            case 402, 429: return "\(name) 额度不足或请求过于频繁。\(detail)"
            case 500...: return "\(name) 服务暂时不可用（HTTP \(status)），请稍后再试。"
            default:
                let mentionsImage = ["image", "vision", "multimodal"].contains { detail.lowercased().contains($0) }
                return mentionsImage
                    ? "Key 有效，但模型「\(config.model)」不能看图，无法用来操作电脑。请换一个支持视觉的模型。"
                    : "请求被拒绝（HTTP \(status)）：\(detail)"
            }
        case let error as URLError:
            switch error.code {
            case .notConnectedToInternet: return "没有网络连接。"
            case .timedOut: return "连接超时，请检查网络或代理。"
            case .cannotFindHost, .dnsLookupFailed: return "找不到服务器，请检查 API Endpoint 是否写对。"
            case .cannotConnectToHost, .networkConnectionLost: return "连不上服务器，请检查网络、代理或 API Endpoint。"
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return "无法建立安全连接，请检查代理设置或 API Endpoint。"
            case .appTransportSecurityRequiresSecureConnection: return "地址必须使用 https://。"
            default: return "网络错误：\(error.localizedDescription)"
            }
        default:
            return error.localizedDescription
        }
    }

    private static func serverMessage(in body: String) -> String {
        let decoded = try? JSONDecoder().decode(JSONValue.self, from: Data(body.utf8))
        // Gemini wraps the error in an array.
        let json = decoded?.arrayValue?.first ?? decoded
        let message = json?["error"]?["message"]?.stringValue ?? json?["message"]?.stringValue ?? body
        return String(message.prefix(200))
    }

    private static func redact(_ text: String, _ apiKey: String) -> String {
        text.replacingOccurrences(of: apiKey, with: "•••")
    }

    private static func success(_ message: String, since start: ContinuousClock.Instant) -> ConnectionReport {
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        return ConnectionReport(succeeded: true, message: "\(message)（\(String(format: "%.1f", seconds)) 秒）")
    }

    private static func failure(_ message: String) -> ConnectionReport {
        ConnectionReport(succeeded: false, message: message)
    }

    /// Some vendors reject images below a minimum size, so this is not a single pixel.
    private static func sampleJPEG() -> Data {
        let context = CGContext(
            data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )
        context?.setFillColor(CGColor(red: 0.1, green: 0.6, blue: 0.9, alpha: 1))
        context?.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        return context?.makeImage().flatMap { ScreenCapturer.encodeJPEG($0, quality: 0.8) } ?? Data()
    }
}
