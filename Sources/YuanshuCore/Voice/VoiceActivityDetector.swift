import Foundation

/// Helpers for 16-bit little-endian mono PCM, the format both realtime APIs use.
public enum PCM16 {
    /// Loudness in dBFS: 0 is full scale, silence is about -96.
    public static func level(of pcm: Data) -> Double {
        let count = pcm.count / 2
        guard count > 0 else { return -96 }
        let sum = pcm.withUnsafeBytes { raw -> Double in
            (0..<count).reduce(0) { total, index in
                let sample = Double(Int16(littleEndian: raw.loadUnaligned(fromByteOffset: index * 2, as: Int16.self))) / 32768
                return total + sample * sample
            }
        }
        return max(-96, 10 * log10(max(sum / Double(count), 1e-10)))
    }

    /// Maps dBFS to 0...1 for drawing.
    public static func meter(_ level: Double) -> Double {
        min(max((level + 55) / 45, 0), 1)
    }

    public static func milliseconds(bytes: Int, sampleRate: Double) -> Int {
        Int((Double(bytes / 2) / sampleRate * 1000).rounded())
    }
}

/// Energy-based voice activity detection with an adaptive noise floor.
///
/// Decides locally when to upload audio and when to cut the assistant off. While the assistant is
/// speaking the bar is higher, so echo left over after echo cancellation does not count as speech.
///
/// Without echo cancellation the microphone hears the full reply. The detector then learns how loud
/// that is and only takes clearly louder speech for an interruption.
public struct VoiceActivityDetector: Sendable {
    public enum Event: Sendable, Equatable {
        case speechStarted
        case speechEnded
    }

    public struct Settings: Sendable {
        /// Quietest level that can count as speech.
        public var minimumLevel = -46.0
        /// How far speech must rise above the background.
        public var margin = 10.0
        public var playbackMinimumLevel = -34.0
        public var playbackMargin = 18.0
        /// Voiced time needed to confirm speech, so clicks and coughs are ignored.
        public var onsetMs = 100
        public var playbackOnsetMs = 180
        /// Must exceed the servers' end-of-turn silence, or they never hear the turn end.
        public var hangoverMs = 900

        // Used while our own voice is audible and nothing cancels it.
        public var echoMinimumLevel = -28.0
        /// How far speech must rise above the loudest echo.
        public var echoMargin = 8.0
        /// Speaking up close to the microphone always gets through, however loud the speaker is.
        public var echoMaximumThreshold = -12.0
        public var echoOnsetMs = 260
        /// Start of the first reply, when the echo's loudness is still unknown and nothing interrupts.
        public var echoLearningMs = 600
        /// Reverberation and buffers outlast the end of playback.
        public var echoTailMs = 300

        public init() {}
    }

    public private(set) var isSpeaking = false
    private let settings: Settings
    private var noiseFloor = -60.0
    private var voicedMs = 0
    private var silentMs = 0
    /// Loudest recent echo. Kept between replies.
    private var echoLevel = -36.0
    private var learnedMs = 0
    private var sincePlaybackMs = Int.max / 2

    public init(settings: Settings = Settings()) {
        self.settings = settings
    }

    public mutating func process(
        level: Double,
        durationMs: Int,
        isPlayingBack: Bool,
        hasHardwareEchoCancellation: Bool = true
    ) -> Event? {
        sincePlaybackMs = isPlayingBack ? 0 : min(sincePlaybackMs + durationMs, Int.max / 2)
        let hearsEcho = !hasHardwareEchoCancellation && sincePlaybackMs < settings.echoTailMs
        if hearsEcho, !isSpeaking, learnedMs < settings.echoLearningMs {
            learnedMs += durationMs
            echoLevel = max(echoLevel, level)
            voicedMs = 0
            return nil
        }

        let threshold: Double
        let onsetMs: Int
        if hearsEcho {
            let aboveEcho = min(echoLevel + settings.echoMargin, settings.echoMaximumThreshold)
            threshold = max(settings.echoMinimumLevel, noiseFloor + settings.playbackMargin, aboveEcho)
            onsetMs = settings.echoOnsetMs
        } else if isPlayingBack {
            threshold = max(settings.playbackMinimumLevel, noiseFloor + settings.playbackMargin)
            onsetMs = settings.playbackOnsetMs
        } else {
            threshold = max(settings.minimumLevel, noiseFloor + settings.margin)
            onsetMs = settings.onsetMs
        }
        // Once speaking, quieter syllables still count.
        let isVoiced = level > (isSpeaking ? threshold - 4 : threshold)
        adaptNoiseFloor(to: level, durationMs: durationMs, isPlayingBack: isPlayingBack || hearsEcho)
        if hearsEcho, !isSpeaking { adaptEchoLevel(to: level, durationMs: durationMs) }

        if isSpeaking {
            silentMs = isVoiced ? 0 : silentMs + durationMs
            guard silentMs >= settings.hangoverMs else { return nil }
            reset()
            return .speechEnded
        }

        voicedMs = isVoiced ? voicedMs + durationMs : max(0, voicedMs - durationMs)
        guard voicedMs >= onsetMs else { return nil }
        isSpeaking = true
        silentMs = 0
        return .speechStarted
    }

    public mutating func reset() {
        isSpeaking = false
        voicedMs = 0
        silentMs = 0
    }

    /// Follows volume changes, but too slowly for someone starting to talk to raise the bar out of reach.
    private mutating func adaptEchoLevel(to level: Double, durationMs: Int) {
        let seconds = Double(durationMs) / 1000
        echoLevel = level > echoLevel
            ? min(level, echoLevel + 10 * seconds)
            : max(level, echoLevel - 2 * seconds, -36)
    }

    private mutating func adaptNoiseFloor(to level: Double, durationMs: Int, isPlayingBack: Bool) {
        // Playback leaks into the microphone and would raise the floor.
        guard !isPlayingBack else { return }
        let perSecond: Double
        if level < noiseFloor {
            perSecond = 6
        } else {
            // During speech, creep up slowly so a fan that just switched on cannot hold the turn open.
            perSecond = isSpeaking ? 0.05 : 0.8
        }
        let step = min(1, perSecond * Double(durationMs) / 1000)
        noiseFloor = min(max(noiseFloor + (level - noiseFloor) * step, -75), -30)
    }
}

/// Holds audio back until speech is confirmed, then releases it including the moment before.
public struct SpeechGate: Sendable {
    public struct Output: Sendable, Equatable {
        public var event: VoiceActivityDetector.Event?
        public var upload: [Data] = []
    }

    private var detector: VoiceActivityDetector
    private let preRollMs: Int
    private var preRoll: [(pcm: Data, ms: Int)] = []

    public init(detector: VoiceActivityDetector = VoiceActivityDetector(), preRollMs: Int = 450) {
        self.detector = detector
        self.preRollMs = preRollMs
    }

    public var isOpen: Bool { detector.isSpeaking }

    public mutating func process(
        _ pcm: Data,
        level: Double,
        durationMs: Int,
        isPlayingBack: Bool,
        hasHardwareEchoCancellation: Bool = true
    ) -> Output {
        let wasOpen = detector.isSpeaking
        let event = detector.process(
            level: level,
            durationMs: durationMs,
            isPlayingBack: isPlayingBack,
            hasHardwareEchoCancellation: hasHardwareEchoCancellation
        )
        if wasOpen { return Output(event: event, upload: [pcm]) }

        preRoll.append((pcm, durationMs))
        if event == .speechStarted {
            let held = preRoll.map(\.pcm)
            preRoll = []
            return Output(event: event, upload: held)
        }
        var total = preRoll.reduce(0) { $0 + $1.ms }
        while total > preRollMs, let first = preRoll.first {
            total -= first.ms
            preRoll.removeFirst()
        }
        return Output(event: event)
    }

    public mutating func reset() {
        detector.reset()
        preRoll = []
    }
}
