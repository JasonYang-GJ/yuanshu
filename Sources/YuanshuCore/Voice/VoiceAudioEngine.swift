@preconcurrency import AVFoundation
import CoreAudio
import Foundation

public enum VoiceAudioEvent: Sendable, Equatable {
    /// Microphone audio, already converted to 16-bit mono at the requested rate.
    case captured(Data)
    case playbackLevel(Double)
    case playbackDrained
    case failed(String)
}

public struct PlaybackPosition: Sendable, Equatable {
    public let itemID: String?
    public let playedMs: Int

    public init(itemID: String?, playedMs: Int) {
        self.itemID = itemID
        self.playedMs = playedMs
    }
}

public protocol VoiceAudioIO: AnyObject, Sendable {
    func start(inputSampleRate: Double, onEvent: @escaping @Sendable (VoiceAudioEvent) -> Void) async throws
    /// Queues 24 kHz 16-bit mono PCM.
    func play(_ pcm: Data, itemID: String?)
    var isPlaying: Bool { get }
    /// False when the microphone also hears our own speaker. Can change when devices are switched.
    var hasHardwareEchoCancellation: Bool { get }
    /// Drops everything queued. Returns how much of the current reply the user actually heard.
    func interruptPlayback() -> PlaybackPosition?
    func stop()
}

public enum VoiceAudioError: Error, LocalizedError {
    case microphoneDenied
    case noInputDevice
    case formatUnsupported
    /// Voice processing switched the microphone to a layout the engine cannot start with.
    case voiceProcessingUnusable(channels: Int)
    case engineFailed(domain: String, code: Int)

    /// Core Audio describes its errors as "The operation couldn't be completed", so keep the code.
    public static func wrapping(_ error: any Error) -> VoiceAudioError {
        if let error = error as? VoiceAudioError { return error }
        let error = error as NSError
        return .engineFailed(domain: error.domain, code: error.code)
    }

    public var errorDescription: String? {
        switch self {
        case .microphoneDenied:
            return "未授予「麦克风」权限，请在系统设置 → 隐私与安全性 → 麦克风中允许元枢。"
        case .noInputDevice:
            return "没有找到可用的麦克风。"
        case .formatUnsupported:
            return "当前音频设备的格式不受支持。"
        case .voiceProcessingUnusable(let channels):
            return "当前麦克风不支持系统回声消除（\(channels) 通道）。"
        case .engineFailed(let domain, let code):
            let cause = switch code {
            case -10875: "音频设备初始化失败"
            case -10868: "音频设备不支持所需的格式"
            case -10851: "音频设备拒绝了当前设置"
            case 560_227_702: "找不到音频设备，它可能刚被拔出" // '!dev'
            default: "音频设备没有响应，来源 \(domain)"
            }
            return "无法启动麦克风：\(cause)（错误码 \(code)）。请在「系统设置 → 声音」检查输入和输出设备后重试。"
        }
    }
}

/// Opens the audio engine with echo cancellation where the devices allow it, and without it
/// everywhere else.
public struct EngineStartup: Sendable {
    /// Devices that refused echo cancellation. Turning it off can itself be reported as a device
    /// change, so trying again on the same devices could go on forever.
    private var refusedRoute: String?

    public init() {}

    /// `attempt` receives whether to use voice processing. Returns whether it ended up in use.
    public mutating func open(
        route: String,
        attempt: (Bool) throws -> Void,
        close: () -> Void,
        pause: () -> Void
    ) throws -> Bool {
        if route != refusedRoute {
            do {
                try attempt(true)
                return true
            } catch {
                close()
                refusedRoute = route
            }
        }
        do {
            try attempt(false)
        } catch {
            // The devices may still be settling after a switch or the attempt above.
            close()
            pause()
            do {
                try attempt(false)
            } catch {
                close()
                throw VoiceAudioError.wrapping(error)
            }
        }
        return false
    }
}

/// Tracks which part of the queued audio has been played.
public struct PlaybackLedger: Sendable {
    public private(set) var queuedFrames = 0
    private var currentItem: String?
    private var playedFrames = 0
    /// Bumped on every flush so late callbacks from dropped buffers are ignored.
    public private(set) var generation = 0

    public init() {}

    public mutating func enqueue(frames: Int, itemID: String?) {
        // With nothing queued this is what plays next; otherwise `finished` notices the change.
        if queuedFrames == 0 { switchItem(to: itemID) }
        queuedFrames += frames
    }

    /// Returns true when nothing is left to play.
    public mutating func finished(frames: Int, itemID: String?, generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        switchItem(to: itemID)
        playedFrames += frames
        queuedFrames = max(0, queuedFrames - frames)
        return queuedFrames == 0
    }

    public mutating func flush(sampleRate: Double) -> PlaybackPosition? {
        guard queuedFrames > 0 else { return nil }
        let position = PlaybackPosition(
            itemID: currentItem,
            playedMs: Int(Double(playedFrames) / sampleRate * 1000)
        )
        queuedFrames = 0
        generation += 1
        return position
    }

    private mutating func switchItem(to itemID: String?) {
        guard itemID != currentItem else { return }
        currentItem = itemID
        playedFrames = 0
    }
}

/// Full-duplex audio on one `AVAudioEngine`, so Apple's voice processing can remove our own
/// playback from the microphone signal (echo cancellation) and allow talking over the assistant.
/// Devices that cannot do this are used without it; `VoiceActivityDetector` then keeps the echo out.
///
/// `@unchecked Sendable`: engine objects are only touched on `queue`; shared state sits behind `lock`.
public final class VoiceAudioEngine: VoiceAudioIO, @unchecked Sendable {
    public static let outputSampleRate = 24_000.0
    private static let chunkMs = 20
    /// Short buffers keep the played position accurate and interruptions quick.
    private static let playbackFrames = 960

    private let queue = DispatchQueue(label: "com.yuanshu.mac.voice-audio", qos: .userInteractive)
    private let lock = NSLock()
    private var ledger = PlaybackLedger()
    private var onEvent: (@Sendable (VoiceAudioEvent) -> Void)?

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var configObserver: (any NSObjectProtocol)?
    private var inputSampleRate = 24_000.0
    private var startup = EngineStartup()
    private var cancelsEcho = false
    /// Calling `setVoiceProcessingEnabled(true)` on some macOS audio routes poisons CoreAudio's
    /// `outputHWFormat` (`-10875`) for the rest of the process even after disabling it, so default
    /// to standard full-duplex `AVAudioEngine` paired with `SpeechGate` software echo gating.
    private let allowVoiceProcessing: Bool

    public init(allowVoiceProcessing: Bool = false) {
        self.allowVoiceProcessing = allowVoiceProcessing
    }

    public static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    public var isPlaying: Bool { lock.withLock { ledger.queuedFrames > 0 } }
    public var hasHardwareEchoCancellation: Bool { lock.withLock { cancelsEcho } }

    public func start(
        inputSampleRate: Double,
        onEvent: @escaping @Sendable (VoiceAudioEvent) -> Void
    ) async throws {
        guard await Self.requestMicrophoneAccess() else { throw VoiceAudioError.microphoneDenied }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
            queue.async { [self] in
                lock.withLock { self.onEvent = onEvent }
                self.inputSampleRate = inputSampleRate
                do {
                    try openEngine()
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    public func play(_ pcm: Data, itemID: String?) {
        let frames = pcm.count / 2
        guard frames > 0 else { return }
        let generation = lock.withLock {
            ledger.enqueue(frames: frames, itemID: itemID)
            return ledger.generation
        }
        queue.async { [self] in
            guard let player, let format = Self.playbackFormat else { return }
            for offset in stride(from: 0, to: frames, by: Self.playbackFrames) {
                guard lock.withLock({ ledger.generation }) == generation else { return }
                let count = min(Self.playbackFrames, frames - offset)
                let start = pcm.startIndex + offset * 2
                let slice = Data(pcm[start..<(start + count * 2)])
                guard let buffer = Self.makeBuffer(slice, format: format) else { continue }
                let level = PCM16.level(of: slice)
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
                    self?.bufferPlayed(frames: count, itemID: itemID, level: level, generation: generation)
                }
            }
            if !player.isPlaying { player.play() }
        }
    }

    public func interruptPlayback() -> PlaybackPosition? {
        let position = lock.withLock { ledger.flush(sampleRate: Self.outputSampleRate) }
        if position != nil {
            queue.async { [self] in player?.stop() }
        }
        return position
    }

    public func stop() {
        lock.withLock {
            onEvent = nil
            _ = ledger.flush(sampleRate: Self.outputSampleRate)
        }
        queue.async { [self] in closeEngine() }
    }

    // MARK: - Engine (on `queue`)

    private static var playbackFormat: AVAudioFormat? {
        AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: outputSampleRate, channels: 1, interleaved: false)
    }

    private func openEngine() throws {
        let cancelsEcho: Bool
        if allowVoiceProcessing {
            cancelsEcho = try startup.open(
                route: Self.currentRoute(),
                attempt: { try openEngine(useVoiceProcessing: $0) },
                close: closeEngine,
                pause: { Thread.sleep(forTimeInterval: 0.2) }
            )
        } else {
            do {
                try openEngine(useVoiceProcessing: false)
            } catch {
                closeEngine()
                Thread.sleep(forTimeInterval: 0.2)
                do {
                    try openEngine(useVoiceProcessing: false)
                } catch {
                    closeEngine()
                    throw VoiceAudioError.wrapping(error)
                }
            }
            cancelsEcho = false
        }
        lock.withLock { self.cancelsEcho = cancelsEcho }
    }

    private func openEngine(useVoiceProcessing: Bool) throws {
        guard let playbackFormat = Self.playbackFormat else { throw VoiceAudioError.formatUnsupported }
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let input = engine.inputNode
        engine.attach(player)
        // From here on `closeEngine` cleans up, whatever goes wrong below.
        self.engine = engine
        self.player = player

        if useVoiceProcessing {
            try input.setVoiceProcessingEnabled(true)
            let channels = Int(input.outputFormat(forBus: 0).channelCount)
            guard channels <= 2 else { throw VoiceAudioError.voiceProcessingUnusable(channels: channels) }
            input.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }

        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)

        let hardwareFormat = input.outputFormat(forBus: 0)
        guard hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 else { throw VoiceAudioError.noInputDevice }
        guard let converter = MicrophoneConverter(from: hardwareFormat, sampleRate: inputSampleRate, chunkMs: Self.chunkMs) else {
            throw VoiceAudioError.formatUnsupported
        }
        input.installTap(onBus: 0, bufferSize: 1024, format: hardwareFormat) { [weak self] buffer, _ in
            for chunk in converter.convert(buffer) { self?.emit(.captured(chunk)) }
        }

        engine.prepare()
        try engine.start()

        // Fired when the user plugs in headphones or switches devices; the engine has stopped by then.
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            queue.async { self.reopenAfterDeviceChange() }
        }
    }

    private func reopenAfterDeviceChange() {
        guard engine != nil else { return }
        let hadAudio = lock.withLock { ledger.flush(sampleRate: Self.outputSampleRate) != nil }
        closeEngine()
        do {
            try openEngine()
            if hadAudio { emit(.playbackDrained) }
        } catch {
            emit(.failed(error.localizedDescription))
        }
    }

    private func closeEngine() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        engine?.inputNode.removeTap(onBus: 0)
        player?.stop()
        engine?.stop()
        // Hands the microphone back in its normal format, which the next engine relies on.
        if let input = engine?.inputNode, input.isVoiceProcessingEnabled {
            try? input.setVoiceProcessingEnabled(false)
        }
        engine = nil
        player = nil
    }

    /// Identifies the microphone and speaker in use.
    private static func currentRoute() -> String {
        [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice].map { selector in
            var address = AudioObjectPropertyAddress(
                mSelector: selector,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var device = AudioDeviceID(kAudioObjectUnknown)
            var size = UInt32(MemoryLayout<AudioDeviceID>.size)
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
            return String(device)
        }.joined(separator: "/")
    }

    private func bufferPlayed(frames: Int, itemID: String?, level: Double, generation: Int) {
        let (isCurrent, drained) = lock.withLock {
            let isCurrent = generation == ledger.generation
            return (isCurrent, ledger.finished(frames: frames, itemID: itemID, generation: generation))
        }
        guard isCurrent else { return }
        emit(.playbackLevel(level))
        if drained { emit(.playbackDrained) }
    }

    private func emit(_ event: VoiceAudioEvent) {
        lock.withLock { onEvent }?(event)
    }

    private static func makeBuffer(_ pcm: Data, format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let frames = pcm.count / 2
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let samples = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            for index in 0..<frames {
                samples[index] = Float(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
            }
        }
        return buffer
    }
}

/// Converts hardware buffers to fixed-size 16-bit mono chunks.
/// `@unchecked Sendable`: used only from the tap callback, which is serial.
public final class MicrophoneConverter: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let output: AVAudioFormat
    private let ratio: Double
    private let chunkBytes: Int
    private var pending = Data()

    public init?(from input: AVAudioFormat, sampleRate: Double, chunkMs: Int) {
        guard let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: input, to: output) else { return nil }
        // Voice processing exposes several channels; the first carries the cleaned-up voice.
        if input.channelCount > 1 { converter.channelMap = [0] }
        self.converter = converter
        self.output = output
        self.ratio = sampleRate / input.sampleRate
        self.chunkBytes = Int(sampleRate) * chunkMs / 1000 * 2
    }

    public func convert(_ buffer: AVAudioPCMBuffer) -> [Data] {
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return [] }
        var isConsumed = false
        var error: NSError?
        converter.convert(to: converted, error: &error) { _, status in
            if isConsumed {
                status.pointee = .noDataNow
                return nil
            }
            isConsumed = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, let samples = converted.int16ChannelData?[0] else { return [] }
        pending.append(Data(bytes: samples, count: Int(converted.frameLength) * 2))

        var chunks: [Data] = []
        while pending.count >= chunkBytes {
            chunks.append(Data(pending.prefix(chunkBytes)))
            pending = Data(pending.dropFirst(chunkBytes))
        }
        return chunks
    }
}
