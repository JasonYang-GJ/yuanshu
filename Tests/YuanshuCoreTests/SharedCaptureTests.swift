import Foundation
import YuanshuCore

/// Counts how many underlying captures exist and how many run at the same time.
private final class CountingCapturer: FrameSessionFactory, @unchecked Sendable {
    private let lock = NSLock()
    private var counts = (opened: 0, running: 0, peak: 0)
    let failure: ScreenCaptureError?

    init(failure: ScreenCaptureError? = nil) { self.failure = failure }

    var opened: Int { lock.withLock { counts.opened } }
    var running: Int { lock.withLock { counts.running } }
    var peak: Int { lock.withLock { counts.peak } }

    func beginSession() -> any FrameSession {
        let isFirst = lock.withLock {
            counts.opened += 1
            counts.running += 1
            counts.peak = max(counts.peak, counts.running)
            return counts.opened == 1
        }
        return Session(owner: self, failure: isFirst ? failure : nil)
    }

    private actor Session: FrameSession {
        let owner: CountingCapturer
        let failure: ScreenCaptureError?
        init(owner: CountingCapturer, failure: ScreenCaptureError?) {
            self.owner = owner
            self.failure = failure
        }
        func latestFrame() async throws -> CapturedFrame {
            if let failure { throw failure }
            return testFrame
        }
        func captureRegion(_ region: NormalizedRect) async throws -> CapturedFrame { testFrame }
        func stop() async { owner.lock.withLock { owner.counts.running -= 1 } }
    }
}

/// Finishes after two looks at the screen.
private actor TwoStepPlanner: DesktopPlannerProvider {
    private var calls = 0
    private(set) var histories: [[String]] = []

    func planNextStep(_ request: PlannerRequest) async throws -> PlannerStepResponse {
        calls += 1
        histories.append(request.historySummaries)
        let action = PlannedDesktopAction(kind: .clipboardRead, label: "读取剪贴板", reason: "")
        return PlannerStepResponse(thought: "", spokenSummary: "好了", actions: calls == 1 ? [action] : [], isComplete: calls > 1)
    }
}

@MainActor
func runSharedCaptureTests() async -> Int {
    var passed = 0

    // Voice keeps watching while the task it started runs: one capture throughout
    do {
        let source = CountingCapturer()
        let shared = SharedScreenCapturer(source: source)
        let rack = SocketRack(), audio = FakeAudio(), planner = TwoStepPlanner()
        let orchestrator = TaskOrchestrator(
            capturer: shared, inputController: FakeInput(), inspector: FakeInspector(),
            takeoverMonitor: TakeoverMonitor(mouseMoveThreshold: .infinity),
            settleDelay: .milliseconds(1), cursorLeadTime: .zero
        )
        var finished = 0
        orchestrator.onPhaseChange = { if case .completed = $0 { finished += 1 } }
        let voice = VoiceSession(
            configuration: VoiceConfiguration(vendor: .gemini), apiKey: "k", audio: audio,
            screen: shared.beginSession(), makeSocket: { rack.make() }
        ) { _ in VoiceCommandResult(succeeded: true, message: "") }
        await voice.start()
        rack.sockets[0].receive(["setupComplete": [:]])
        func screenshots() -> Int { rack.sockets[0].sent.filter { $0["realtimeInput"]?["video"] != nil }.count }

        for round in 1...2 {
            orchestrator.start(goal: "整理剪贴板", provider: round == 1 ? planner : TwoStepPlanner())
            await eventually("task \(round) done") { finished == round }
        }
        try? await Task.sleep(for: .milliseconds(30))
        assertEqual(source.running, 1, "the task's end leaves the conversation's capture alone")
        audio.speak(milliseconds: 400)
        await eventually("voice still sees the screen") { screenshots() == 1 }
        await voice.stop()
        await eventually("capture released with the last user") { source.running == 0 }
        assertEqual(source.opened, 1, "one capture for everything")
        assertEqual(source.peak, 1, "never two streams")

        let histories = await planner.histories
        assertEqual(histories.last?.last?.contains("剪贴板里的字"), true, "JSON planners get the clipboard text through the history")
        passed += 1
    }

    // Leases: a stopped one is dead, a double stop does not close someone else's capture
    do {
        let source = CountingCapturer()
        let shared = SharedScreenCapturer(source: source)
        let first = shared.beginSession(), second = shared.beginSession()
        await first.stop()
        await first.stop()
        assertEqual((try? await first.latestFrame()) == nil, true, "stopped lease gives no frames")
        assertEqual(try? await second.latestFrame().imageWidth, 1280, "the other one still does")
        await second.stop()
        assertEqual(source.running, 0, "closed")
        let third = shared.beginSession()
        assertEqual(source.opened, 2, "opens again when needed")
        await third.stop()
        passed += 1
    }

    // The user stopped the capture from the menu bar: a task started later gets a new one
    do {
        let source = CountingCapturer(failure: .stoppedByUser)
        let shared = SharedScreenCapturer(source: source)
        let voice = shared.beginSession()
        assertEqual((try? await voice.latestFrame()) == nil, true, "stopped by the user")
        let task = shared.beginSession()
        assertEqual(try? await task.latestFrame().imageWidth, 1280, "new task works")
        await voice.stop()
        await task.stop()
        assertEqual(source.running, 0, "both closed")
        passed += 1
    }

    // Concurrent first requests open the stream once; cancelling one caller does not hurt the rest
    do {
        let flight = SingleFlight<Int>(), runs = Collector<Int>()
        let operation: @Sendable () async throws -> Int = {
            runs.add(1)
            try await Task.sleep(for: .milliseconds(60))
            return 7
        }
        let callers = (0..<10).map { _ in Task { try await flight.run(operation) } }
        try? await Task.sleep(for: .milliseconds(20))
        callers[0].cancel()
        for caller in callers { assertEqual(try? await caller.value, 7, "shared result") }
        assertEqual(runs.values.count, 1, "ran once")
        _ = try? await flight.run(operation)
        assertEqual(runs.values.count, 2, "runs again later")
        passed += 1
    }
    return passed
}
