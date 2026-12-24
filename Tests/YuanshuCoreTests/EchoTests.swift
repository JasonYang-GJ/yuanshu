import Foundation
import YuanshuCore

func runEchoTests() -> Int {
    var passed = 0
    let startError = NSError(domain: "com.apple.coreaudio.avfaudio", code: -10875)

    // Engine start: echo cancellation first, plain engine when that fails for any reason
    do {
        var log: [String] = []
        var failures: [Bool: Int] = [:]
        func open(_ startup: inout EngineStartup, _ route: String = "mic/speaker") -> Result<Bool, any Error> {
            log = []
            return Result {
                try startup.open(route: route, attempt: { useVoiceProcessing in
                    log.append(useVoiceProcessing ? "vp" : "plain")
                    if let left = failures[useVoiceProcessing], left > 0 {
                        failures[useVoiceProcessing] = left - 1
                        throw startError
                    }
                }, close: { log.append("close") }, pause: { log.append("pause") })
            }
        }

        var good = EngineStartup()
        assertEqual(try? open(&good).get(), true, "echo cancellation in use")
        assertEqual(log, ["vp"], "nothing else tried")

        var startup = EngineStartup()
        failures = [true: .max]
        assertEqual(try? open(&startup).get(), false, "falls back")
        assertEqual(log, ["vp", "close", "plain"], "first engine closed before the second opens")
        assertEqual(try? open(&startup).get(), false, "device change on the same devices")
        assertEqual(log, ["plain"], "no second try that could loop")
        failures = [:]
        assertEqual(try? open(&startup, "mic/headphones").get(), true, "other devices get their own chance")

        var settling = EngineStartup()
        failures = [true: 1, false: 1]
        assertEqual(try? open(&settling).get(), false, "recovers from a device that is still settling")
        assertEqual(log, ["vp", "close", "plain", "close", "pause", "plain"], "one retry")

        var broken = EngineStartup()
        failures = [true: .max, false: .max]
        guard case .failure(let error) = open(&broken) else { fail("must fail") }
        assertEqual(log.last, "close", "nothing left open")
        assertEqual(error.localizedDescription.contains("-10875"), true, "error code shown")
        assertEqual(error.localizedDescription.contains("无法启动麦克风"), true, "in Chinese")
        assertEqual(VoiceAudioError.wrapping(VoiceAudioError.noInputDevice).localizedDescription, "没有找到可用的麦克风。", "own errors unchanged")
        passed += 1
    }

    // Detection on speakers without echo cancellation
    do {
        /// Feeds levels in 20 ms steps; returns after how many ms speech was detected.
        func feed(_ detector: inout VoiceActivityDetector, _ levels: [Double], ms: Int, playing: Bool = true, cancelled: Bool = false) -> Int? {
            for (index, elapsed) in stride(from: 20, through: ms, by: 20).enumerated() {
                let event = detector.process(
                    level: levels[(index / 5) % levels.count], durationMs: 20, isPlayingBack: playing, hasHardwareEchoCancellation: cancelled
                )
                if event == .speechStarted { return elapsed }
            }
            return nil
        }
        let echo = [-22.0, -35, -25, -40, -23]

        var plain = VoiceActivityDetector()
        assertEqual(feed(&plain, echo, ms: 10_000), nil, "ten seconds of our own voice")
        assertEqual(feed(&plain, [-26], ms: 280, playing: false), nil, "nor its tail after playback ends")
        assertEqual(feed(&plain, echo, ms: 3000), nil, "nor the next reply")
        assertEqual(feed(&plain, [-10], ms: 600) != nil, true, "speaking up interrupts")

        var loud = VoiceActivityDetector()
        assertEqual(feed(&loud, [-10, -20], ms: 5000), nil, "very loud speaker")
        assertEqual(feed(&loud, [-8], ms: 600), 260, "the bar is capped, so the user is never locked out")

        var quiet = VoiceActivityDetector()
        assertEqual(feed(&quiet, [-60], ms: 2000), nil, "headphones: no echo")
        let onset = feed(&quiet, [-24], ms: 600)
        assertEqual(onset, 260, "headphones: ordinary raised voice is enough")

        var cancelled = VoiceActivityDetector()
        assertEqual(feed(&cancelled, [-24], ms: 600, cancelled: true), 180, "hardware cancellation keeps the lower bar")
        var idle = VoiceActivityDetector()
        assertEqual(feed(&idle, [-30], ms: 600, playing: false), 100, "nothing playing: as quick as ever")
        passed += 1
    }
    return passed
}
