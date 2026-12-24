import CoreGraphics
import Foundation
import YuanshuCore

func call(_ id: String, _ name: String, _ input: String, toolset: Bool = true) -> String {
    let marker = toolset ? #""toolset_name":"computer","# : ""
    return #"{"type":"tool_use","id":"\#(id)","name":"\#(name)",\#(marker)"input":\#(input)}"#
}

func reply(_ blocks: [String], stop: String = "tool_use") -> String {
    """
    {"content":[\(blocks.joined(separator: ","))],"stop_reason":"\(stop)",
     "usage":{"input_tokens":12,"cache_read_input_tokens":3400,"cache_creation_input_tokens":560}}
    """
}

let finished = reply([#"{"type":"text","text":"已完成"}"#], stop: "end_turn")

func makeProvider() -> ClaudeComputerUseProvider {
    ClaudeComputerUseProvider(
        config: ProviderConfiguration(provider: .claude, endpoint: "https://stub.test/v1/messages"),
        apiKey: "test-key",
        session: StubURLProtocol.makeSession()
    )
}

private func removingCacheMarks(_ value: JSONValue) -> JSONValue {
    switch value {
    case .array(let items):
        return .array(items.map(removingCacheMarks))
    case .object(let fields):
        return .object(fields.filter { $0.key != "cache_control" }.mapValues(removingCacheMarks))
    default:
        return value
    }
}

private func countCacheMarks(_ value: JSONValue) -> Int {
    switch value {
    case .array(let items): return items.reduce(0) { $0 + countCacheMarks($1) }
    case .object(let fields): return fields.reduce(0) { $0 + ($1.key == "cache_control" ? 1 : countCacheMarks($1.value)) }
    default: return 0
    }
}

func runNativeProviderTests() async -> Int {
    var passed = 0

    // Tool calls map to actions, with screenshot pixels converted to normalized coordinates
    do {
        StubURLProtocol.reset(responses: [reply([
            #"{"type":"thinking","thinking":"","signature":"sig=="}"#,
            #"{"type":"text","text":"正在整理文件"}"#,
            call("t1", "left_click", #"{"coordinate":[640,400],"text":"shift"}"#),
            call("t2", "triple_click", #"{"coordinate":[64,80]}"#),
            call("t3", "left_click_drag", #"{"start_coordinate":[128,80],"coordinate":[1280,800]}"#),
            call("t4", "key", #"{"text":"cmd+shift+s","repeat":2}"#),
            call("t5", "scroll", #"{"scroll_direction":"down","scroll_amount":3}"#),
            call("t6", "left_click", #"{"coordinate":[5000,1]}"#),
            call("t7", "open_app", #"{"app_name":"备忘录"}"#, toolset: false)
        ])])
        let provider = makeProvider()
        let plan = try await provider.planNextStep(PlannerRequest(userGoal: "整理文件", frame: testFrame))
        let actions = plan.actions
        assertEqual(actions.map(\.kind), [.click, .tripleClick, .drag, .key, .scroll, .unsupported, .openApp], "action kinds")
        assertEqual(actions[0].point, NormalizedPoint(x: 500, y: 500), "pixel to normalized")
        assertEqual(actions[0].modifiers, ["shift"], "click modifiers")
        assertEqual(actions[2].point, NormalizedPoint(x: 100, y: 100), "drag start")
        assertEqual(actions[2].endPoint, NormalizedPoint(x: 1000, y: 1000), "drag end")
        assertEqual(actions[3].repeatCount, 2, "key repeat")
        assertEqual(actions[4].scrollDeltaY, -300, "scroll down is negative")
        assertEqual(actions[6].appName, "备忘录", "custom tool")
        assertEqual(plan.spokenSummary, "正在整理文件", "narration")
        let usage = await provider.lastUsage
        assertEqual(usage?.cacheReadTokens, 3400, "cache usage is reported")
        passed += 1
    } catch { fail("tool mapping: \(error)") }

    // Second request: every call answered, history untouched, cache breakpoints within the limit
    do {
        StubURLProtocol.reset(responses: [
            reply([
                #"{"type":"thinking","thinking":"","signature":"sig=="}"#,
                call("t1", "left_click", #"{"coordinate":[10,10]}"#),
                call("t2", "key", #"{"text":"bogus"}"#),
                call("t3", "screenshot", "{}")
            ]),
            reply([call("t4", "wait", #"{"duration":0.1}"#)]),
            finished
        ])
        let provider = makeProvider()
        let snapshot = await FakeInspector().snapshot()
        func request(_ outcomes: [ActionOutcome]) -> PlannerRequest {
            PlannerRequest(userGoal: "测试", frame: testFrame, interface: snapshot, outcomes: outcomes)
        }
        _ = try await provider.planNextStep(request([]))
        _ = try await provider.planNextStep(request([
            ActionOutcome(callID: "t1", result: .success("OK")),
            ActionOutcome(callID: "t2", result: .failure("无法识别的按键：bogus")),
            ActionOutcome(callID: "t3", result: .skipped)
        ]))
        let last = try await provider.planNextStep(request([ActionOutcome(callID: "t4", result: .success("OK"))]))
        assertEqual(last.isComplete, true, "end_turn completes the task")

        let bodies = StubURLProtocol.bodies
        assertEqual(bodies.count, 3, "request count")
        assertEqual(bodies[0]["tools"]?.arrayValue?.first, ["type": "computer_toolset_20260801"], "toolset declared")
        assertEqual(bodies.allSatisfy { countCacheMarks($0) <= 4 }, true, "at most 4 cache breakpoints")
        assertEqual(bodies[2]["system"]?.arrayValue?.first?["cache_control"], ["type": "ephemeral"], "system prompt cached")

        // The cached prefix must be byte-identical from one request to the next.
        for (earlier, later) in zip(bodies, bodies.dropFirst()) {
            let before = removingCacheMarks(earlier), after = removingCacheMarks(later)
            assertEqual(before["system"], after["system"], "system unchanged")
            assertEqual(before["tools"], after["tools"], "tools unchanged")
            let old = before["messages"]?.arrayValue ?? [], new = after["messages"]?.arrayValue ?? []
            assertEqual(Array(new.prefix(old.count)), old, "history is append-only")
        }

        let messages = bodies[1]["messages"]?.arrayValue ?? []
        assertEqual(messages[1]["content"]?.arrayValue?.first?["signature"], "sig==", "thinking echoed back")
        let results = messages[2]["content"]?.arrayValue ?? []
        assertEqual(results.prefix(3).compactMap { $0["tool_use_id"]?.stringValue }, ["t1", "t2", "t3"], "every call answered in order")
        assertEqual(results.prefix(3).allSatisfy { $0["toolset_name"] == "computer" }, true, "toolset_name echoed")
        assertEqual(results[1]["is_error"], true, "failure reported")
        assertEqual(results[2]["content"], "Not executed: an earlier computer action in this turn failed.", "halt text")
        assertEqual(results.last?["type"], "image", "current screen follows a failed batch")
        passed += 1
    } catch { fail("conversation: \(error)") }

    // Truncated and refused replies never produce runnable actions
    do {
        for stop in ["max_tokens", "refusal"] {
            StubURLProtocol.reset(responses: [reply([call("t1", "left_click", #"{"coordinate":[1,1]}"#)], stop: stop)])
            let plan = try? await makeProvider().planNextStep(PlannerRequest(userGoal: "x", frame: testFrame))
            assertEqual(plan == nil, true, "\(stop) must not return actions")
        }
        passed += 1
    }

    // JSON planner still works for OpenAI-compatible vendors and receives the accessibility context
    do {
        StubURLProtocol.reset(responses: [
            #"{"choices":[{"message":{"content":"{\"thought\":\"\",\"spokenSummary\":\"拖动\",\"isComplete\":false,\"actions\":[{\"kind\":\"drag\",\"label\":\"拖动\",\"reason\":\"\",\"point\":{\"x\":1,\"y\":2},\"endPoint\":{\"x\":3,\"y\":4}}]}"}}]}"#
        ])
        let provider = HttpVisionPlannerProvider(
            config: ProviderConfiguration(provider: .qwen, endpoint: "https://stub.test/v1"),
            apiKey: "k",
            session: StubURLProtocol.makeSession()
        )
        let plan = try await provider.planNextStep(PlannerRequest(
            userGoal: "拖", frame: testFrame, interface: await FakeInspector().snapshot()
        ))
        assertEqual(plan.actions.first?.endPoint, NormalizedPoint(x: 3, y: 4), "JSON drag endPoint")
        let sent = String(decoding: (try? StubURLProtocol.bodies[0].encoded()) ?? Data(), as: UTF8.self)
        assertEqual(sent.contains("新建文件夹"), true, "controls sent to JSON planner")
        passed += 1
    } catch { fail("JSON planner: \(error)") }

    return passed
}

@MainActor final class Harness {
    let session = FakeFrameSession()
    let input = FakeInput()
    let orchestrator: TaskOrchestrator
    /// Someone moving the mouse while the tests run must not stop the fake task.
    let monitor = TakeoverMonitor(mouseMoveThreshold: .infinity)
    var phases: [OrchestratorPhase] = []
    var cues: [OverlayCue] = []
    var onConfirm: Bool?

    init(inspector: FakeInspector = FakeInspector(), launchTimeout: Duration = .milliseconds(50)) {
        orchestrator = TaskOrchestrator(
            capturer: FakeCapturer(session: session),
            inputController: input,
            inspector: inspector,
            takeoverMonitor: monitor,
            settleDelay: .milliseconds(1),
            launchTimeout: launchTimeout
        )
        orchestrator.onOverlayChange = { [weak self] cue in if let cue { self?.cues.append(cue) } }
        orchestrator.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            phases.append(phase)
            if case .awaitingHighRiskConfirmation = phase, let answer = onConfirm {
                Task { self.orchestrator.resolveHighRiskConfirmation(approved: answer) }
            }
        }
    }

    var confirmations: Int {
        phases.filter { if case .awaitingHighRiskConfirmation = $0 { true } else { false } }.count
    }

    func run(
        _ responses: [String],
        goal: String = "测试",
        canAct: Bool = true,
        provider: (any DesktopPlannerProvider)? = nil
    ) async {
        StubURLProtocol.reset(responses: responses)
        orchestrator.start(goal: goal, canAct: canAct, provider: provider ?? makeProvider())
        await waitForEnd()
    }

    func waitForEnd() async {
        await wait { [self] in
            switch phases.last {
            case .completed, .failed, .takenOver, .guiding: return true
            default: return false
            }
        }
    }

    func wait(_ condition: () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            if ContinuousClock.now > deadline { fail("timed out; phases: \(phases)") }
            try? await Task.sleep(for: .milliseconds(2))
        }
    }
}

@MainActor
func runOrchestratorTests() async -> Int {
    var passed = 0

    // Batch runs in order on the right display; a failed call stops the batch but not the task
    do {
        let harness = Harness()
        await harness.run([
            reply([
                call("t1", "left_click_drag", #"{"start_coordinate":[0,0],"coordinate":[640,400]}"#),
                call("t2", "triple_click", #"{"coordinate":[640,400]}"#),
                call("t3", "key", #"{"text":"bogus"}"#),
                call("t4", "type", #"{"text":"不应输入"}"#)
            ]),
            finished
        ])
        assertEqual(harness.input.log, ["drag 1000,0->2280,800", "click left x3 2280,800"], "batch stops at first failure")
        assertEqual(harness.phases.last, .completed("已完成"), "task recovers and completes")
        let results = StubURLProtocol.bodies[1]["messages"]?.arrayValue?.last?["content"]?.arrayValue ?? []
        assertEqual(results.filter { $0["is_error"] == true }.count, 2, "failed and skipped calls reported")
        await harness.wait { harness.input.releases > 0 }
        passed += 1
    }

    // The overlay learns the step and target first; the click waits for the cursor, and Esc during
    // that wait means no click at all
    do {
        let harness = Harness()
        var events: [String] = []
        harness.orchestrator.onStepChange = { step, limit in events.append("step \(step)/\(limit)") }
        harness.orchestrator.onOverlayChange = { if let point = $0?.pointInCGCoords { events.append("aim \(Int(point.x))") } }
        harness.orchestrator.onPointerPress = { events.append("press, clicks so far: \(harness.input.log.count)") }
        let click = reply([call("t1", "left_click", #"{"coordinate":[640,400]}"#)])
        let started = ContinuousClock.now
        await harness.run([click, finished])
        assertEqual(events, ["step 1/15", "aim 2280", "press, clicks so far: 0", "step 2/15"], "order of overlay events")
        assertEqual(ContinuousClock.now - started >= .milliseconds(TaskOrchestrator.cursorGlideMilliseconds), true, "click waited")
        harness.input.onSyntheticCursorMove?(CGPoint(x: 5, y: 6))

        let interrupted = Harness()
        interrupted.orchestrator.onOverlayChange = { cue in
            guard cue?.pointInCGCoords != nil else { return }
            Task { interrupted.orchestrator.cancel(reasonText: "Esc") }
        }
        await interrupted.run([click, finished])
        try? await Task.sleep(for: .milliseconds(300))
        assertEqual(interrupted.input.log, [], "taken over before the click landed")
        passed += 1
    }

    // Local fast paths: run without clicks, refuse other schemes, ask before an unexpected clipboard read
    do {
        let harness = Harness()
        await harness.run([
            reply([
                call("t1", "open_url", #"{"url":"https://example.com/a"}"#, toolset: false),
                call("t2", "clipboard_write", #"{"text":"第一行\n第二行"}"#, toolset: false),
                call("t3", "key", #"{"text":"cmd+v"}"#),
                call("t4", "clipboard_read", "{}", toolset: false)
            ]),
            finished
        ])
        assertEqual(harness.input.log, ["url https://example.com/a", "copy 第一行\n第二行", "key cmd+v x1", "read clipboard"], "fast paths")
        assertEqual(harness.confirmations, 0, "no confirmation: the task itself filled the clipboard")
        assertEqual(harness.phases.contains(.executing("打开网址 example.com")), true, "the real site is shown")
        let results = StubURLProtocol.bodies[1]["messages"]?.arrayValue?.last?["content"]?.arrayValue ?? []
        assertEqual(results[3]["content"]?.arrayValue?[0]["text"]?.stringValue?.contains("第二行"), true, "clipboard text returned")

        let blocked = Harness()
        blocked.onConfirm = true
        await blocked.run([reply([call("t1", "open_url", #"{"url":"file:///etc/passwd"}"#, toolset: false)]), finished])
        assertEqual(blocked.input.log, [], "file URL never opened")
        assertEqual(blocked.confirmations, 0, "refused outright, not offered for approval")
        let refusal = StubURLProtocol.bodies[1]["messages"]?.arrayValue?.last?["content"]?.arrayValue?[0]
        assertEqual(refusal?["is_error"], true, "the model is told")

        let read = reply([call("t1", "clipboard_read", "{}", toolset: false)])
        let curious = Harness()
        curious.onConfirm = false
        await curious.run([read, finished])
        assertEqual(curious.confirmations, 1, "unrelated task has to ask")
        assertEqual(curious.input.log, [], "declined read never happens")
        let asked = Harness()
        await asked.run([read, finished], goal: "把剪贴板里的内容翻译成英文")
        assertEqual(asked.confirmations, 0, "the user asked for it")
        assertEqual(asked.input.log, ["read clipboard"], "read once")
        passed += 1
    }

    // One approval covers the matching next step only
    do {
        let ask = reply([call("c1", "confirm_high_risk", #"{"action":"发送消息给张三","reason":"会发出消息"}"#, toolset: false)])
        let press = reply([call("t1", "key", #"{"text":"Return"}"#)])
        let chat = FakeInspector(label: "删除聊天", bundleID: "com.tencent.xinWeChat")

        let once = Harness(inspector: chat)
        once.onConfirm = true
        await once.run([ask, press, finished])
        assertEqual(once.confirmations, 1, "send approved once")
        assertEqual(once.input.log, ["key Return x1"], "approved step runs")

        let twice = Harness(inspector: chat)
        twice.onConfirm = true
        await twice.run([ask, press, press, finished])
        assertEqual(twice.confirmations, 2, "approval is used up")

        let mismatch = Harness(inspector: chat)
        mismatch.onConfirm = true
        await mismatch.run([ask, reply([call("t1", "left_click", #"{"coordinate":[5,5]}"#)]), finished])
        assertEqual(mismatch.confirmations, 2, "send approval does not cover delete")

        let declined = Harness(inspector: chat)
        declined.onConfirm = false
        await declined.run([press, finished])
        assertEqual(declined.input.log, [], "declined step never runs")
        passed += 1
    }

    // Cancelling aborts the in-flight HTTP request and stops capture right away
    do {
        let harness = Harness()
        StubURLProtocol.reset(responses: [])
        harness.orchestrator.start(goal: "测试", provider: makeProvider())
        await harness.wait { !StubURLProtocol.bodies.isEmpty }
        let cancelledAt = ContinuousClock.now
        harness.orchestrator.cancel(reasonText: "停止")
        await harness.wait { StubURLProtocol.stoppedAt != nil }
        let latency = (StubURLProtocol.stoppedAt ?? .now) - cancelledAt
        assertEqual(latency < .milliseconds(200), true, "request aborted promptly (took \(latency))")
        try? await Task.sleep(for: .milliseconds(50))
        let stopped = await harness.session.stopped
        assertEqual(stopped, true, "capture stopped")
        assertEqual(harness.phases.last, .takenOver("停止"), "no late phase after cancel")
        passed += 1
    }

    return passed
}

func fail(_ message: String) -> Never {
    fputs("FAIL: \(message)\n", stderr)
    exit(1)
}
