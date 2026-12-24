import Foundation

public enum RealtimeVendor: String, Codable, Sendable, CaseIterable, Identifiable {
    case openai
    case gemini

    public var id: String { rawValue }

    /// Voice reuses the API key saved for this provider.
    public var provider: ProviderKind {
        switch self {
        case .openai: return .openai
        case .gemini: return .gemini
        }
    }

    public var displayName: String {
        switch self {
        case .openai: return "OpenAI Realtime"
        case .gemini: return "Gemini Live"
        }
    }

    public var defaultModel: String {
        switch self {
        case .openai: return "gpt-realtime-2.1"
        case .gemini: return "gemini-live-1"
        }
    }

    public var inputSampleRate: Double {
        switch self {
        case .openai: return 24_000
        case .gemini: return 16_000
        }
    }

    public var defaultEndpoint: String {
        switch self {
        case .openai: return "wss://api.openai.com/v1/realtime"
        case .gemini:
            return "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent"
        }
    }

    public func makeWire(model: String, endpoint: String? = nil) -> any RealtimeWire {
        let endpoint = endpoint ?? defaultEndpoint
        switch self {
        case .openai: return OpenAIRealtimeWire(model: model, endpoint: endpoint)
        case .gemini: return GeminiLiveWire(model: model, endpoint: endpoint)
        }
    }
}

/// How the assistant answers someone who talks to it.
public enum ReplyStyle: String, Codable, Sendable, CaseIterable, Identifiable {
    /// Written on the desktop, without a sound.
    case text
    case voice

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .text: return "文字（写在桌面上，不出声）"
        case .voice: return "语音（念出来）"
        }
    }
}

public struct VoiceConfiguration: Codable, Sendable, Equatable {
    public var vendor: RealtimeVendor
    public var model: String
    /// Send a screenshot along with each thing the user says.
    public var sharesScreen: Bool
    /// WebSocket address of a proxy or relay. Empty means the vendor's own server.
    public var endpoint: String
    public var replyStyle: ReplyStyle

    public init(
        vendor: RealtimeVendor = .openai,
        model: String? = nil,
        sharesScreen: Bool = true,
        endpoint: String = "",
        replyStyle: ReplyStyle = .text
    ) {
        self.replyStyle = replyStyle
        self.vendor = vendor
        self.model = model ?? vendor.defaultModel
        self.sharesScreen = sharesScreen
        self.endpoint = endpoint
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        vendor = try container.decode(RealtimeVendor.self, forKey: .vendor)
        model = try container.decode(String.self, forKey: .model)
        sharesScreen = try container.decode(Bool.self, forKey: .sharesScreen)
        // Missing from settings saved by earlier versions.
        endpoint = try container.decodeIfPresent(String.self, forKey: .endpoint) ?? ""
        replyStyle = try container.decodeIfPresent(ReplyStyle.self, forKey: .replyStyle) ?? .text
    }

    public func makeWire() -> any RealtimeWire {
        let custom = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return vendor.makeWire(
            model: model.trimmingCharacters(in: .whitespacesAndNewlines),
            endpoint: custom.isEmpty ? nil : custom
        )
    }
}

public struct RealtimeTool: Sendable, Equatable {
    public let name: String
    public let description: String
    public let parameters: JSONValue

    public init(name: String, description: String, parameters: JSONValue) {
        self.name = name
        self.description = description
        self.parameters = parameters
    }
}

public struct RealtimeToolCall: Sendable, Equatable {
    public let id: String
    public let name: String
    public let arguments: JSONValue

    public init(id: String, name: String, arguments: JSONValue) {
        self.id = id
        self.name = name
        self.arguments = arguments
    }
}

public struct RealtimeSetup: Sendable {
    public let instructions: String
    public let tools: [RealtimeTool]
    public let resumeHandle: String?
    public let replyStyle: ReplyStyle

    public init(instructions: String, tools: [RealtimeTool], resumeHandle: String? = nil, replyStyle: ReplyStyle = .voice) {
        self.replyStyle = replyStyle
        self.instructions = instructions
        self.tools = tools
        self.resumeHandle = resumeHandle
    }
}

/// Vendor-neutral things the client says.
public enum RealtimeCommand: Sendable {
    case audio(Data)
    /// The local voice detector closed; no audio follows until the next utterance.
    case audioPaused
    case screen(jpeg: Data)
    case toolResult(RealtimeToolCall, output: String, speak: Bool)
    /// Background information, optionally asking the model to say something about it.
    case message(String, speak: Bool)
    case interrupt(PlaybackPosition?, cancelResponse: Bool)
    case keepAlive
}

/// Vendor-neutral things the server says.
public enum RealtimeEvent: Sendable, Equatable {
    case ready
    case turnStarted
    /// 24 kHz 16-bit mono PCM.
    case audio(Data, itemID: String?)
    case assistantTranscript(String)
    case userTranscript(String, isDelta: Bool)
    /// The server heard the user talk over the reply and stopped generating.
    case interrupted
    case toolCalls([RealtimeToolCall])
    case turnFinished(toolCalls: [RealtimeToolCall], error: String?)
    case resumeHandle(String)
    case goingAway
    case error(String)
}

/// Translates between the neutral types above and one vendor's JSON. Stateless.
public protocol RealtimeWire: Sendable {
    func request(apiKey: String) throws -> URLRequest
    func setupMessage(_ setup: RealtimeSetup) -> JSONValue
    /// Whether the setup goes out right after connecting, or only after the server's greeting.
    var sendsSetupImmediately: Bool { get }
    func isGreeting(_ message: JSONValue) -> Bool
    func encode(_ command: RealtimeCommand) -> [JSONValue]
    func decode(_ message: JSONValue) -> [RealtimeEvent]
}

public enum RealtimeError: Error, LocalizedError {
    case invalidModel(String)
    case invalidEndpoint(String)
    case insecureEndpoint

    public var errorDescription: String? {
        switch self {
        case .invalidModel(let model): return "无效的语音模型名称：\(model)"
        case .invalidEndpoint(let text): return "语音地址无效，应以 wss:// 开头：\(text)"
        case .insecureEndpoint: return "ws:// 不加密，会泄露 API Key。除本机地址外请使用 wss://。"
        }
    }
}

enum RealtimeEndpoint {
    static func parse(_ text: String) throws -> URLComponents {
        guard let components = URLComponents(string: text), let host = components.host, !host.isEmpty else {
            throw RealtimeError.invalidEndpoint(text)
        }
        switch components.scheme?.lowercased() {
        case "wss":
            return components
        case "ws":
            guard ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) else { throw RealtimeError.insecureEndpoint }
            return components
        default:
            throw RealtimeError.invalidEndpoint(text)
        }
    }
}

// MARK: - OpenAI Realtime

public struct OpenAIRealtimeWire: RealtimeWire {
    private let model: String
    private let endpoint: String

    public init(model: String, endpoint: String = RealtimeVendor.openai.defaultEndpoint) {
        self.model = model
        self.endpoint = endpoint
    }

    public let sendsSetupImmediately = false

    public func isGreeting(_ message: JSONValue) -> Bool {
        message["type"]?.stringValue == "session.created"
    }

    public func request(apiKey: String) throws -> URLRequest {
        var components = try RealtimeEndpoint.parse(endpoint)
        // Relays such as Azure put their own parameters in the address.
        let others = (components.queryItems ?? []).filter { $0.name != "model" }
        components.queryItems = others + [URLQueryItem(name: "model", value: model)]
        guard !model.isEmpty, let url = components.url else { throw RealtimeError.invalidModel(model) }
        var request = URLRequest(url: url)
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    public func setupMessage(_ setup: RealtimeSetup) -> JSONValue {
        let format: JSONValue = ["type": "audio/pcm", "rate": 24_000]
        let isSpoken = setup.replyStyle == .voice
        return [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "output_modalities": [isSpoken ? "audio" : "text"],
                "instructions": .string(setup.instructions),
                "audio": [
                    "input": [
                        "format": format,
                        "transcription": ["model": "gpt-transcribe"],
                        // `semantic_vad` can wait seconds for more audio, which the local gate would withhold.
                        "turn_detection": [
                            "type": "server_vad",
                            "threshold": .double(0.5),
                            "prefix_padding_ms": 300,
                            "silence_duration_ms": 500,
                            "create_response": true,
                            "interrupt_response": true
                        ]
                    ],
                    "output": ["format": format, "voice": "marin"]
                ],
                "tools": .array(setup.tools.map { tool in
                    [
                        "type": "function",
                        "name": .string(tool.name),
                        "description": .string(tool.description),
                        "parameters": tool.parameters
                    ]
                }),
                "tool_choice": "auto"
            ]
        ]
    }

    public func encode(_ command: RealtimeCommand) -> [JSONValue] {
        switch command {
        case .audio(let pcm):
            return [["type": "input_audio_buffer.append", "audio": .string(pcm.base64EncodedString())]]
        case .audioPaused, .keepAlive:
            return []
        case .screen(let jpeg):
            return [Self.userItem([
                "type": "input_image",
                "image_url": .string("data:image/jpeg;base64,\(jpeg.base64EncodedString())")
            ])]
        case .toolResult(let call, let output, let speak):
            let item: JSONValue = [
                "type": "conversation.item.create",
                "item": ["type": "function_call_output", "call_id": .string(call.id), "output": .string(output)]
            ]
            return speak ? [item, ["type": "response.create"]] : [item]
        case .message(let text, let speak):
            let item = Self.userItem(["type": "input_text", "text": .string(text)])
            return speak ? [item, ["type": "response.create"]] : [item]
        case .interrupt(let position, let cancelResponse):
            var messages: [JSONValue] = cancelResponse ? [["type": "response.cancel"]] : []
            if let position, let itemID = position.itemID {
                // Makes the model remember only what the user actually heard.
                messages.append([
                    "type": "conversation.item.truncate",
                    "item_id": .string(itemID),
                    "content_index": 0,
                    "audio_end_ms": .int(Int64(position.playedMs))
                ])
            }
            return messages
        }
    }

    public func decode(_ message: JSONValue) -> [RealtimeEvent] {
        switch message["type"]?.stringValue {
        case "session.updated":
            return [.ready]
        case "response.created":
            return [.turnStarted]
        case "response.output_audio.delta":
            guard let pcm = message["delta"]?.stringValue.flatMap({ Data(base64Encoded: $0) }) else { return [] }
            return [.audio(pcm, itemID: message["item_id"]?.stringValue)]
        case "response.output_audio_transcript.delta", "response.output_text.delta":
            return message["delta"]?.stringValue.map { [.assistantTranscript($0)] } ?? []
        case "conversation.item.input_audio_transcription.completed":
            return message["transcript"]?.stringValue.map { [.userTranscript($0, isDelta: false)] } ?? []
        case "input_audio_buffer.speech_started":
            return [.interrupted]
        case "response.done":
            return [decodeFinishedResponse(message["response"])]
        case "error":
            return [.error(message["error"]?["message"]?.stringValue ?? "语音服务返回未知错误")]
        default:
            return []
        }
    }

    private func decodeFinishedResponse(_ response: JSONValue?) -> RealtimeEvent {
        switch response?["status"]?.stringValue {
        case "completed":
            let calls = (response?["output"]?.arrayValue ?? []).compactMap { item -> RealtimeToolCall? in
                guard item["type"]?.stringValue == "function_call",
                      let id = item["call_id"]?.stringValue,
                      let name = item["name"]?.stringValue else { return nil }
                let arguments = item["arguments"]?.stringValue.flatMap {
                    try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8))
                }
                return RealtimeToolCall(id: id, name: name, arguments: arguments ?? [:])
            }
            return .turnFinished(toolCalls: calls, error: nil)
        case "failed":
            let detail = response?["status_details"]?["error"]
            return .turnFinished(
                toolCalls: [],
                error: detail?["message"]?.stringValue ?? detail?["code"]?.stringValue ?? "语音回复失败"
            )
        default:
            // Cancelled or incomplete: a function call in here may be cut off, so never run it.
            return .turnFinished(toolCalls: [], error: nil)
        }
    }

    private static func userItem(_ content: JSONValue) -> JSONValue {
        [
            "type": "conversation.item.create",
            "item": ["type": "message", "role": "user", "content": .array([content])]
        ]
    }
}

// MARK: - Gemini Live

public struct GeminiLiveWire: RealtimeWire {
    private let model: String
    private let endpoint: String

    public init(model: String, endpoint: String = RealtimeVendor.gemini.defaultEndpoint) {
        self.endpoint = endpoint
        self.model = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
    }

    public let sendsSetupImmediately = true

    public func isGreeting(_ message: JSONValue) -> Bool { false }

    /// Older Live models always wait for tool results and know no `scheduling`.
    private var supportsScheduling: Bool {
        ["gemini-live-", "gemini-4-live", "gemini-3.8-live"].contains { model.hasPrefix($0) }
    }

    public func request(apiKey: String) throws -> URLRequest {
        guard !model.isEmpty else { throw RealtimeError.invalidModel(model) }
        guard let url = try RealtimeEndpoint.parse(endpoint).url else { throw RealtimeError.invalidEndpoint(endpoint) }
        var request = URLRequest(url: url)
        // A header rather than the documented `?key=`, so the key cannot end up in a logged URL.
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        return request
    }

    public func setupMessage(_ setup: RealtimeSetup) -> JSONValue {
        [
            "setup": [
                "model": .string("models/\(model)"),
                "generationConfig": [
                    // The only thing Live models offer. Written replies come from the transcript below.
                    "responseModalities": ["AUDIO"],
                    // Without a language the voice is conditioned on en-US and speaks Chinese with an accent.
                    "speechConfig": [
                        "languageCode": "zh-Hans",
                        "voiceConfig": ["prebuiltVoiceConfig": ["voiceName": "Kore"]]
                    ]
                ],
                "systemInstruction": ["parts": [["text": .string(setup.instructions)]]],
                "tools": [["functionDeclarations": .array(setup.tools.map { tool in
                    [
                        "name": .string(tool.name),
                        "description": .string(tool.description),
                        "parameters": tool.parameters
                    ]
                })]],
                "realtimeInputConfig": [
                    "automaticActivityDetection": ["prefixPaddingMs": 100, "silenceDurationMs": 500],
                    "activityHandling": "START_OF_ACTIVITY_INTERRUPTS"
                ],
                "inputAudioTranscription": [:],
                "outputAudioTranscription": [:],
                // Sessions with images end after two minutes unless old context may be dropped.
                "contextWindowCompression": ["slidingWindow": [:]],
                "sessionResumption": setup.resumeHandle.map { ["handle": .string($0)] } ?? [:]
            ]
        ]
    }

    public func encode(_ command: RealtimeCommand) -> [JSONValue] {
        switch command {
        case .audio(let pcm):
            return [Self.audio(pcm)]
        case .audioPaused:
            return [["realtimeInput": ["audioStreamEnd": true]]]
        case .keepAlive:
            // The server hangs up after 120 s without input; 100 ms of silence counts as input.
            return [Self.audio(Data(count: 3_200)), ["realtimeInput": ["audioStreamEnd": true]]]
        case .screen(let jpeg):
            return [["realtimeInput": ["video": [
                "mimeType": "image/jpeg",
                "data": .string(jpeg.base64EncodedString())
            ]]]]
        case .toolResult(let call, let output, let speak):
            var response: [String: JSONValue] = [
                "id": .string(call.id),
                "name": .string(call.name),
                "response": ["result": .string(output)]
            ]
            if supportsScheduling { response["scheduling"] = speak ? "WHEN_IDLE" : "SILENT" }
            return [["toolResponse": ["functionResponses": .array([.object(response)])]]]
        case .message(let text, let speak):
            return [["clientContent": [
                "turns": [["role": "user", "parts": [["text": .string(text)]]]],
                "turnComplete": .bool(speak)
            ]]]
        case .interrupt:
            // The server notices the user's speech itself and drops what was not played.
            return []
        }
    }

    public func decode(_ message: JSONValue) -> [RealtimeEvent] {
        var events: [RealtimeEvent] = []
        if message["setupComplete"] != nil { events.append(.ready) }

        if let content = message["serverContent"] {
            if let text = content["inputTranscription"]?["text"]?.stringValue {
                events.append(.userTranscript(text, isDelta: true))
            }
            if let text = content["outputTranscription"]?["text"]?.stringValue {
                events.append(.assistantTranscript(text))
            }
            for part in content["modelTurn"]?["parts"]?.arrayValue ?? [] {
                if let pcm = part["inlineData"]?["data"]?.stringValue.flatMap({ Data(base64Encoded: $0) }) {
                    events.append(.audio(pcm, itemID: nil))
                }
            }
            if content["interrupted"] == true { events.append(.interrupted) }
            if content["turnComplete"] == true { events.append(.turnFinished(toolCalls: [], error: nil)) }
        }

        let calls = (message["toolCall"]?["functionCalls"]?.arrayValue ?? []).compactMap { call -> RealtimeToolCall? in
            guard let id = call["id"]?.stringValue, let name = call["name"]?.stringValue else { return nil }
            return RealtimeToolCall(id: id, name: name, arguments: call["args"] ?? [:])
        }
        if !calls.isEmpty { events.append(.toolCalls(calls)) }

        if let update = message["sessionResumptionUpdate"], update["resumable"] == true,
           let handle = update["newHandle"]?.stringValue {
            events.append(.resumeHandle(handle))
        }
        if message["goAway"] != nil { events.append(.goingAway) }
        return events
    }

    private static func audio(_ pcm: Data) -> JSONValue {
        ["realtimeInput": ["audio": [
            "mimeType": "audio/pcm;rate=16000",
            "data": .string(pcm.base64EncodedString())
        ]]]
    }
}
