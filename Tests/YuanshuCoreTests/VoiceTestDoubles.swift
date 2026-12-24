import Foundation
import Network
import YuanshuCore

/// 20 ms of a tone at the given loudness, 24 kHz mono unless stated otherwise.
func tone(dBFS: Double, sampleRate: Double = 24_000, milliseconds: Int = 20) -> Data {
    let amplitude = pow(10, dBFS / 20) * 2.squareRoot() * 32767
    let count = Int(sampleRate) * milliseconds / 1000
    return (0..<count).reduce(into: Data()) { data, index in
        let sample = Int16(min(32767, amplitude * sin(Double(index) * 2 * .pi * 440 / sampleRate)))
        withUnsafeBytes(of: sample.littleEndian) { data.append(contentsOf: $0) }
    }
}

final class FakeAudio: VoiceAudioIO, @unchecked Sendable {
    private let lock = NSLock()
    private var onEvent: (@Sendable (VoiceAudioEvent) -> Void)?
    private var state = (played: [Data](), interruptions: 0, stopped: false, playing: false, cancelsEcho: true, item: String?.none)

    var played: [Data] { lock.withLock { state.played } }
    var interruptions: Int { lock.withLock { state.interruptions } }
    var stopped: Bool { lock.withLock { state.stopped } }
    var isPlaying: Bool { lock.withLock { state.playing } }
    var hasHardwareEchoCancellation: Bool {
        get { lock.withLock { state.cancelsEcho } }
        set { lock.withLock { state.cancelsEcho = newValue } }
    }

    func start(inputSampleRate: Double, onEvent: @escaping @Sendable (VoiceAudioEvent) -> Void) async throws {
        lock.withLock { self.onEvent = onEvent }
    }
    func play(_ pcm: Data, itemID: String?) {
        lock.withLock {
            state.played.append(pcm)
            state.playing = true
            state.item = itemID
        }
    }
    func interruptPlayback() -> PlaybackPosition? {
        lock.withLock {
            guard state.playing else { return nil }
            state.playing = false
            state.interruptions += 1
            return PlaybackPosition(itemID: state.item, playedMs: 340)
        }
    }
    func stop() { lock.withLock { state.stopped = true } }

    func finishPlayback() {
        lock.withLock { state.playing = false }
        lock.withLock { onEvent }?(.playbackDrained)
    }
    func speak(milliseconds: Int, dBFS: Double = -20) {
        let handler = lock.withLock { onEvent }
        for _ in 0..<(milliseconds / 20) { handler?(.captured(tone(dBFS: dBFS))) }
    }
    func silence(milliseconds: Int) { speak(milliseconds: milliseconds, dBFS: -70) }
}

/// Records what the session sends and lets the test play the server.
final class FakeSocket: RealtimeSocket, @unchecked Sendable {
    private let lock = NSLock()
    private var onEvent: (@Sendable (RealtimeSocketEvent) -> Void)?
    private var messages: [JSONValue] = []
    private var isClosed = false

    var sent: [JSONValue] { lock.withLock { messages } }
    var closed: Bool { lock.withLock { isClosed } }
    var types: [String] { sent.compactMap { $0["type"]?.stringValue } }

    func open(_ request: URLRequest, onEvent: @escaping @Sendable (RealtimeSocketEvent) -> Void) {
        lock.withLock { self.onEvent = onEvent }
    }
    func send(_ text: String) {
        guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) else { return }
        lock.withLock { messages.append(value) }
    }
    func close() { lock.withLock { isClosed = true } }

    func receive(_ message: JSONValue) {
        guard let data = try? message.encoded() else { return }
        lock.withLock { onEvent }?(.message(data))
    }
    func drop(_ info: RealtimeCloseInfo) { lock.withLock { onEvent }?(.closed(info)) }
    func forget() { lock.withLock { messages = [] } }
}

final class SocketRack: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeSocket] = []
    var sockets: [FakeSocket] { lock.withLock { made } }
    func make() -> FakeSocket {
        let socket = FakeSocket()
        lock.withLock { made.append(socket) }
        return socket
    }
}

final class Collector<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [Value] = []
    var values: [Value] { lock.withLock { items } }
    func add(_ value: Value) { lock.withLock { items.append(value) } }
}

/// Polls instead of sleeping a fixed time, so tests are fast and not flaky.
@MainActor
func eventually(_ message: String, line: Int = #line, _ condition: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !condition() {
        if ContinuousClock.now > deadline {
            fputs("FAIL [line \(line)] timed out: \(message)\n", stderr)
            exit(1)
        }
        try? await Task.sleep(for: .milliseconds(3))
    }
}

/// Minimal real WebSocket server on localhost: greets with a binary frame, echoes text, and closes
/// with a policy code when asked to.
final class LocalWebSocketServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "test.ws-server")

    init() throws {
        let parameters = NWParameters.tcp
        let options = NWProtocolWebSocket.Options()
        options.maximumMessageSize = 32 << 20
        parameters.defaultProtocolStack.applicationProtocols.insert(options, at: 0)
        parameters.requiredInterfaceType = .loopback
        listener = try NWListener(using: parameters)
    }

    func start() async -> UInt16 {
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            Self.reply(Data("greeting".utf8), opcode: .binary, on: connection)
            Self.serve(connection)
        }
        return await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state {
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port?.rawValue ?? 0)
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    private static func serve(_ connection: NWConnection) {
        connection.receiveMessage { data, _, _, error in
            guard error == nil, let data else { return }
            if data == Data("close".utf8) {
                let metadata = NWProtocolWebSocket.Metadata(opcode: .close)
                metadata.closeCode = .protocolCode(.policyViolation)
                let context = NWConnection.ContentContext(identifier: "close", metadata: [metadata])
                connection.send(content: Data("test reason".utf8), contentContext: context, completion: .idempotent)
                return
            }
            reply(data, opcode: .text, on: connection)
            serve(connection)
        }
    }

    private static func reply(_ data: Data, opcode: NWProtocolWebSocket.Opcode, on connection: NWConnection) {
        let context = NWConnection.ContentContext(identifier: "reply", metadata: [NWProtocolWebSocket.Metadata(opcode: opcode)])
        connection.send(content: data, contentContext: context, completion: .idempotent)
    }
}
