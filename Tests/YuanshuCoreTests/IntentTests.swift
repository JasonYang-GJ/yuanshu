import CoreGraphics
import Foundation
import YuanshuCore

/// Always returns the same reply of a JSON planner.
private struct JSONReply: DesktopPlannerProvider {
    let json: String
    func planNextStep(_ request: PlannerRequest) async throws -> PlannerStepResponse {
        try HttpVisionPlannerProvider.parsePlannerResponse(from: json)
    }
}

@MainActor
func runIntentTests() async -> Int {
    var passed = 0
    let highlight = call("h1", "highlight", #"{"region":[640,400,704,440],"caption":"点这里切换深色外观"}"#, toolset: false)

    // "Where is it": an annotation on the right spot, no input at all, and the task is over
    do {
        let harness = Harness()
        await harness.run([reply([highlight])], goal: "暗黑模式在哪？")
        assertEqual(harness.phases.last, .guiding("点这里切换深色外观"), "ends on the annotation")
        assertEqual(harness.input.log, [], "real mouse untouched")
        assertEqual(harness.monitor.watchesMouse, false, "moving the mouse while waiting is fine")
        assertEqual(harness.cues.map(\.style), [.highlight], "annotation only, no assistant cursor")
        let box = harness.cues.first?.rectInCGCoords ?? .zero
        assertEqual([box.minX, box.minY, box.width, box.height].map { Int($0.rounded()) }, [2280, 800, 128, 80], "box in screen coordinates")

        // A click planned after it is dropped, from either kind of planner.
        let eager = Harness()
        await eager.run([reply([highlight, call("t1", "left_click", #"{"coordinate":[640,400]}"#)])])
        assertEqual(eager.input.log, [], "native: click after highlight never runs")
        let json = Harness()
        await json.run([], provider: JSONReply(json: """
        {"thought":"","spokenSummary":"导出在这里","isComplete":false,"actions":[
          {"kind":"highlight","label":"导出","reason":"","targetBox":{"x":100,"y":100,"width":50,"height":50}},
          {"kind":"click","label":"导出","reason":"","point":{"x":120,"y":120}}]}
        """))
        assertEqual(json.phases.last, .guiding("导出在这里"), "JSON planner")
        assertEqual(json.input.log, [], "JSON: click after highlight never runs")
        passed += 1
    }

    // Bad boxes go back to Claude; without any position the text is still shown, but no annotation
    do {
        let harness = Harness()
        await harness.run([
            reply([call("h0", "highlight", #"{"region":[700,400,640,440],"caption":"这里"}"#, toolset: false)]),
            reply([highlight])
        ])
        let first = StubURLProtocol.bodies[1]["messages"]?.arrayValue?.last?["content"]?.arrayValue?[0]
        assertEqual(first?["is_error"], true, "inverted box reported")
        assertEqual(harness.phases.last, .guiding("点这里切换深色外观"), "second try works")

        let vague = Harness()
        await vague.run([], provider: JSONReply(json:
            #"{"thought":"","spokenSummary":"在系统设置里","isComplete":true,"actions":[{"kind":"highlight","label":"","reason":""}]}"#))
        assertEqual(vague.phases.last, .completed("在系统设置里"), "text answer")
        assertEqual(vague.cues, [], "nothing to clear")
        passed += 1
    }

    // Requests are carried out with the assistant's cursor; questions are answered without either
    do {
        let harness = Harness()
        await harness.run([
            reply([
                call("t1", "open_app", #"{"app_name":"备忘录"}"#, toolset: false),
                call("t2", "left_click", #"{"coordinate":[640,400]}"#),
                call("t3", "type", #"{"text":"会议纪要"}"#)
            ]),
            finished
        ], goal: "帮我打开备忘录写点东西")
        assertEqual(harness.input.log, ["open 备忘录", "click left x1 2280,800", "type 会议纪要"], "done without a mode switch")
        assertEqual(harness.cues.allSatisfy { $0.style == .action }, true, "assistant cursor")
        assertEqual(harness.phases.last, .completed("已完成"), "completed")

        let armed = Harness()
        var watched: Bool?
        armed.input.onOpen = { watched = armed.monitor.watchesMouse }
        await armed.run([reply([call("t1", "open_app", #"{"app_name":"备忘录"}"#, toolset: false)]), finished])
        assertEqual(watched, true, "mouse takeover is armed before the first action, even one without a click")

        let question = Harness()
        await question.run([finished], goal: "这个窗口是做什么的？")
        assertEqual(question.phases.last, .completed("已完成"), "answered")
        assertEqual(question.input.log.isEmpty && question.cues.isEmpty, true, "nothing touched, nothing drawn")
        passed += 1
    }

    // High-risk steps still wait for the user
    do {
        let harness = Harness(inspector: FakeInspector(label: "发送"))
        harness.onConfirm = false
        await harness.run([reply([call("t1", "left_click", #"{"coordinate":[640,400]}"#)]), finished], goal: "帮我把消息发出去")
        assertEqual(harness.confirmations, 1, "asks first")
        assertEqual(harness.input.log, [], "declined, so nothing is sent")
        let pointing = Harness(inspector: FakeInspector(label: "发送"))
        await pointing.run([reply([highlight])], goal: "发送按钮在哪？")
        assertEqual(pointing.confirmations, 0, "pointing at it needs no confirmation")
        passed += 1
    }

    // Without the accessibility permission: pointing works, acting ends with a hint, the model is told
    do {
        let pointing = Harness()
        await pointing.run([reply([highlight])], goal: "导出在哪", canAct: false)
        assertEqual(pointing.phases.last, .guiding("点这里切换深色外观"), "annotation still works")
        let told = String(decoding: (try? StubURLProtocol.bodies[0]["messages"]?.encoded()) ?? Data(), as: UTF8.self)
        assertEqual(told.contains("不能操作键盘和鼠标"), true, "the model knows its limits")

        for step in [call("t1", "open_app", #"{"app_name":"备忘录"}"#, toolset: false), call("t1", "left_click", #"{"coordinate":[1,1]}"#)] {
            let acting = Harness()
            await acting.run([reply([step])], canAct: false)
            assertEqual(acting.input.log, [], "nothing runs that Esc could not stop")
            if case .failed(let message)? = acting.phases.last {
                assertEqual(message.contains("辅助功能"), true, "names the permission")
            } else { fail("expected a hint, got \(acting.phases)") }
        }
        passed += 1
    }

    // Prompts and tools no longer mention a mode, and offer `highlight` everywhere
    do {
        StubURLProtocol.reset(responses: [finished])
        _ = try? await makeProvider().planNextStep(PlannerRequest(userGoal: "x", frame: testFrame))
        let native = StubURLProtocol.bodies[0]
        assertEqual(native["tools"]?.arrayValue?.contains { $0["name"] == "highlight" }, true, "native highlight tool")

        StubURLProtocol.reset(responses: [#"{"choices":[{"message":{"content":"{}"}}]}"#])
        let provider = HttpVisionPlannerProvider(
            config: ProviderConfiguration(provider: .qwen, endpoint: "https://stub.test/v1"), apiKey: "k", session: StubURLProtocol.makeSession()
        )
        _ = try? await provider.planNextStep(PlannerRequest(userGoal: "x", frame: testFrame))
        let json = StubURLProtocol.bodies[0]

        let rack = SocketRack()
        let voice = VoiceSession(configuration: VoiceConfiguration(vendor: .gemini), apiKey: "k", audio: FakeAudio(), makeSocket: { rack.make() }) { _ in
            VoiceCommandResult(succeeded: true, message: "")
        }
        await voice.start()
        await eventually("voice setup") { !rack.sockets.isEmpty && !rack.sockets[0].sent.isEmpty }
        let spoken = rack.sockets[0].sent[0]
        await voice.stop()

        for (name, body) in [("native", native), ("JSON", json), ("voice", spoken)] {
            let text = String(decoding: (try? body.encoded()) ?? Data(), as: UTF8.self)
            assertEqual(text.contains("指路模式") || text.contains("执行模式") || text.contains(#""mode""#), false, "\(name): no modes")
            assertEqual(text.contains("先判断用户想要什么"), true, "\(name): decides by itself")
        }
        passed += 1
    }
    return passed
}
