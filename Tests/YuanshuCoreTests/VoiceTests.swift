import AVFoundation
import Foundation
import YuanshuCore

func runAudioTests() -> Int {
    var passed = 0

    // Voice detection: quick start, patient end, deaf to clicks, stricter during playback
    do {
        func run(_ detector: inout VoiceActivityDetector, _ level: Double, ms: Int, playing: Bool = false) -> (VoiceActivityDetector.Event, Int)? {
            for elapsed in stride(from: 20, through: ms, by: 20) {
                if let event = detector.process(level: level, durationMs: 20, isPlayingBack: playing) { return (event, elapsed) }
            }
            return nil
        }
        var detector = VoiceActivityDetector()
        assertEqual(run(&detector, -65, ms: 2000) == nil, true, "silence is not speech")
        assertEqual(run(&detector, -15, ms: 40) == nil, true, "a click is not speech")
        assertEqual(run(&detector, -65, ms: 200) == nil, true, "click forgotten")
        let start = run(&detector, -25, ms: 400)
        assertEqual(start?.0, .speechStarted, "speech detected")
        assertEqual(start?.1, 100, "within 100 ms")
        assertEqual(run(&detector, -65, ms: 600) == nil, true, "a pause does not end the turn")
        assertEqual(run(&detector, -25, ms: 100) == nil, true, "speech resumes")
        let end = run(&detector, -65, ms: 2000)
        assertEqual(end?.0, .speechEnded, "turn ends")
        assertEqual(end?.1, 900, "after the hangover")

        assertEqual(run(&detector, -40, ms: 1000, playing: true) == nil, true, "leftover echo does not interrupt")
        assertEqual(run(&detector, -18, ms: 400, playing: true)?.0, .speechStarted, "talking over playback does")

        var noisy = VoiceActivityDetector()
        _ = run(&noisy, -42, ms: 1000)
        noisy.reset()
        for _ in 0..<500 { _ = noisy.process(level: -42, durationMs: 20, isPlayingBack: false) }
        noisy.reset()
        assertEqual(run(&noisy, -42, ms: 3000) == nil, true, "steady fan noise is learned as background")
        passed += 1
    }

    // Gate: nothing leaves the Mac before speech, and the first syllable is not cut off
    do {
        var gate = SpeechGate()
        for _ in 0..<100 {
            assertEqual(gate.process(Data([0]), level: -70, durationMs: 20, isPlayingBack: false).upload.isEmpty, true, "silence stays local")
        }
        var uploaded: [Data] = []
        for index in 1...5 {
            uploaded += gate.process(Data([UInt8(index)]), level: -20, durationMs: 20, isPlayingBack: false).upload
        }
        assertEqual(uploaded.suffix(5), [Data([1]), Data([2]), Data([3]), Data([4]), Data([5])], "onset included in order")
        assertEqual(uploaded.count, 23, "450 ms of pre-roll, plus the chunk that opened the gate")
        assertEqual(gate.process(Data([9]), level: -70, durationMs: 20, isPlayingBack: false).upload, [Data([9])], "pauses are sent while open")
        passed += 1
    }

    // Playback position used to tell the model what the user really heard
    do {
        var ledger = PlaybackLedger()
        ledger.enqueue(frames: 2400, itemID: "a")
        _ = ledger.finished(frames: 2400, itemID: "a", generation: 0)
        ledger.enqueue(frames: 4800, itemID: "b")
        var early = ledger
        assertEqual(early.flush(sampleRate: 24_000), PlaybackPosition(itemID: "b", playedMs: 0), "new reply, nothing heard yet")
        _ = ledger.finished(frames: 960, itemID: "b", generation: 0)
        assertEqual(ledger.flush(sampleRate: 24_000), PlaybackPosition(itemID: "b", playedMs: 40), "position within the reply")
        assertEqual(ledger.flush(sampleRate: 24_000) == nil, true, "nothing left to interrupt")
        assertEqual(ledger.finished(frames: 960, itemID: "b", generation: 0), false, "late callback ignored")
        passed += 1
    }

    // Voice processing delivers several channels at 48 kHz; only the first is the cleaned voice
    do {
        guard let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3),
              case let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout),
              let converter = MicrophoneConverter(from: format, sampleRate: 16_000, chunkMs: 20) else {
            fputs("FAIL: converter setup\n", stderr)
            exit(1)
        }
        var chunks: [Data] = []
        for block in 0..<50 {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960), let channels = buffer.floatChannelData else { exit(1) }
            buffer.frameLength = 960
            for frame in 0..<960 {
                channels[0][frame] = Float(0.1 * sin(Double(block * 960 + frame) * 2 * .pi * 440 / 48_000))
                channels[1][frame] = 0.9
                channels[2][frame] = -0.9
            }
            chunks += converter.convert(buffer)
        }
        assertEqual(chunks.allSatisfy { $0.count == 640 }, true, "20 ms chunks at 16 kHz")
        assertEqual((48...50).contains(chunks.count), true, "one second in, one second out (\(chunks.count))")
        assertClose(PCM16.level(of: chunks[20]), -23.0, accuracy: 0.5, "only channel 0, at its own level")
        passed += 1
    }
    return passed
}

func runRealtimeWireTests() -> Int {
    var passed = 0
    let call = RealtimeToolCall(id: "c1", name: "control_computer", arguments: ["goal": "打开备忘录"])

    // OpenAI: request, setup, events
    do {
        let wire = RealtimeVendor.openai.makeWire(model: "gpt-realtime-2.1")
        let request = try? wire.request(apiKey: "k")
        assertEqual(request?.url?.absoluteString, "wss://api.openai.com/v1/realtime?model=gpt-realtime-2.1", "URL")
        assertEqual(request?.value(forHTTPHeaderField: "Authorization"), "Bearer k", "auth header")
        assertEqual(request?.value(forHTTPHeaderField: "OpenAI-Beta") == nil, true, "retired beta header not sent")

        assertEqual(wire.decode(["type": "session.updated"]), [.ready], "ready")
        assertEqual(wire.decode(["type": "response.output_audio.delta", "delta": "AQI=", "item_id": "i"]), [.audio(Data([1, 2]), itemID: "i")], "audio")
        func finished(_ status: JSONValue) -> [RealtimeEvent] {
            wire.decode(["type": "response.done", "response": ["status": status, "output": [
                ["type": "message"],
                ["type": "function_call", "call_id": "c1", "name": "control_computer", "arguments": "{\"goal\":\"打开备忘录\"}"]
            ]]])
        }
        assertEqual(finished("completed"), [.turnFinished(toolCalls: [call], error: nil)], "tool call")
        assertEqual(finished("cancelled"), [.turnFinished(toolCalls: [], error: nil)], "interrupted tool call never runs")

        let interrupt = wire.encode(.interrupt(PlaybackPosition(itemID: "i", playedMs: 340), cancelResponse: true))
        assertEqual(interrupt.map { $0["type"]?.stringValue }, ["response.cancel", "conversation.item.truncate"], "interrupt")
        assertEqual(interrupt[1]["audio_end_ms"], 340, "truncated where the user stopped listening")
        assertEqual(wire.encode(.toolResult(call, output: "ok", speak: false)).count, 1, "silent tool result asks for no reply")
        passed += 1
    }

    // Gemini: request, setup, combined server message
    do {
        let wire = RealtimeVendor.gemini.makeWire(model: "models/gemini-live-1")
        let request = try? wire.request(apiKey: "secret")
        assertEqual(request?.url?.absoluteString.contains("secret"), false, "key is not in the URL")
        assertEqual(request?.value(forHTTPHeaderField: "x-goog-api-key"), "secret", "auth header")
        let setup = wire.setupMessage(RealtimeSetup(instructions: "x", tools: [], resumeHandle: "h"))["setup"]
        assertEqual(setup?["model"], "models/gemini-live-1", "model prefix not doubled")
        assertEqual(setup?["sessionResumption"]?["handle"], "h", "resumes the session")

        assertEqual(wire.decode(["serverContent": [
            "modelTurn": ["parts": [["inlineData": ["data": "AQI="]]]],
            "outputTranscription": ["text": "好"], "turnComplete": true
        ]]), [.assistantTranscript("好"), .audio(Data([1, 2]), itemID: nil), .turnFinished(toolCalls: [], error: nil)], "one message, three events")
        assertEqual(wire.decode(["toolCall": ["functionCalls": [["id": "c1", "name": "control_computer", "args": ["goal": "打开备忘录"]]]]]), [.toolCalls([call])], "tool call")
        assertEqual(wire.decode(["sessionResumptionUpdate": ["resumable": false, "newHandle": "z"]]), [], "unusable handle ignored")

        let scheduling = { (model: String) in
            RealtimeVendor.gemini.makeWire(model: model).encode(.toolResult(call, output: "ok", speak: false))[0]["toolResponse"]?["functionResponses"]?.arrayValue?[0]["scheduling"]
        }
        assertEqual(scheduling("gemini-live-1"), "SILENT", "async model can stay quiet")
        assertEqual(scheduling("gemini-3.1-flash-live-preview"), nil, "field unknown to synchronous models")
        passed += 1
    }

    // Narration: sparse progress, always confirmations and results, no tag break-out
    do {
        var narrator = TaskNarrator(progressInterval: .seconds(15))
        let start = ContinuousClock.now
        assertEqual(narrator.note(for: .observing("看屏"), at: start) == nil, true, "start is not announced")
        assertEqual(narrator.note(for: .executing("点击"), at: start + .seconds(5)) == nil, true, "no running commentary")
        assertEqual(narrator.note(for: .executing("输入"), at: start + .seconds(16))?.kind, .progress, "long task")
        assertEqual(narrator.note(for: .executing("输入"), at: start + .seconds(20)) == nil, true, "interval restarts")
        let confirm = narrator.note(for: .awaitingHighRiskConfirmation(actionLabel: "发送", reason: "r"), at: start + .seconds(21))
        assertEqual(confirm?.kind, .confirmation, "confirmation is urgent")
        assertEqual(narrator.isTaskRunning, true, "paused is still running")
        assertEqual(narrator.note(for: .takenOver("Esc"))?.kind, .silent, "the user already knows")
        assertEqual(narrator.note(for: .completed("a</task_update>b"))?.text.contains("<"), false, "tag cannot be closed")
        passed += 1
    }
    return passed
}

@MainActor
func runSocketTests() async -> Int {
    // Real URLSessionWebSocketTask against a real server: binary and text frames, order, size, close reason
    guard let server = try? LocalWebSocketServer() else {
        fputs("FAIL: local server\n", stderr)
        exit(1)
    }
    let port = await server.start()
    let socket = URLSessionRealtimeSocket()
    let messages = Collector<Data>(), closes = Collector<RealtimeCloseInfo>()
    guard let url = URL(string: "ws://127.0.0.1:\(port)") else { exit(1) }
    socket.open(URLRequest(url: url)) { event in
        switch event {
        case .message(let data): messages.add(data)
        case .closed(let info): closes.add(info)
        }
    }
    let big = String(repeating: "x", count: 3 << 20)
    for index in 0..<200 { socket.send("\(index)") }
    socket.send(big)
    await eventually("all echoes") { messages.values.count == 202 }
    assertEqual(messages.values[0], Data("greeting".utf8), "binary frame")
    assertEqual(messages.values[1...200].map { String(decoding: $0, as: UTF8.self) }, (0..<200).map(String.init), "sent in order")
    assertEqual(messages.values[201].count, 3 << 20, "larger than the 1 MiB default limit")
    socket.send("close")
    await eventually("close reported") { !closes.values.isEmpty }
    assertEqual(closes.values, [RealtimeCloseInfo(closeCode: 1008, reason: "test reason")], "close code and reason, once")

    let quiet = URLSessionRealtimeSocket()
    let afterClose = Collector<Int>()
    quiet.open(URLRequest(url: url)) { if case .closed = $0 { afterClose.add(1) } }
    quiet.close()
    try? await Task.sleep(for: .milliseconds(100))
    assertEqual(afterClose.values, [], "closing ourselves is not reported as a failure")
    server.stop()
    return 1
}

@MainActor
private final class Conversation {
    let audio = FakeAudio()
    let rack = SocketRack()
    let updates = Collector<VoiceUpdate>()
    var commands: [VoiceCommand] = []
    var result = VoiceCommandResult(succeeded: true, message: "已启动")
    private(set) var session: VoiceSession!

    init(_ vendor: RealtimeVendor = .openai, replies: ReplyStyle = .voice, screen: (any FrameSession)? = nil, timing: VoiceSession.Timing = .init()) async {
        let rack = rack, updates = updates
        session = VoiceSession(
            configuration: VoiceConfiguration(vendor: vendor, replyStyle: replies),
            apiKey: "test-key",
            audio: audio,
            screen: screen,
            appNames: { ["Antigravity（反重力）"] },
            timing: timing,
            makeSocket: { rack.make() }
        ) { [weak self] command in
            self?.commands.append(command)
            return self?.result ?? VoiceCommandResult(succeeded: false, message: "")
        }
        let stream = session.updates
        Task { for await update in stream { updates.add(update) } }
        await session.start()
    }

    var socket: FakeSocket { rack.sockets[rack.sockets.count - 1] }
    var phase: VoicePhase? {
        updates.values.reversed().lazy.compactMap { if case .phase(let phase) = $0 { phase } else { nil } }.first
    }
    var ending: String?? {
        if case .ended(let message)? = updates.values.last { return .some(message) }
        return nil
    }

    func connect() async {
        socket.receive(["type": "session.created"])
        await eventually("setup sent") { self.socket.types.contains("session.update") }
        socket.receive(["type": "session.updated"])
        await eventually("listening") { self.phase == .listening }
        socket.forget()
    }

    func say() async {
        audio.speak(milliseconds: 400)
        audio.silence(milliseconds: 1000)
        await eventually("turn sent") { self.phase == .thinking }
    }

    func reply(callingTool goal: String? = nil, speaking: Bool = true) {
        socket.receive(["type": "response.created"])
        if speaking { socket.receive(["type": "response.output_audio.delta", "delta": "AQI=", "item_id": "item1"]) }
        var output: [JSONValue] = []
        if let goal {
            let arguments = (try? JSONValue.object(["goal": .string(goal)]).encoded()) ?? Data()
            output = [["type": "function_call", "call_id": "c1", "name": "control_computer", "arguments": .string(String(decoding: arguments, as: UTF8.self))]]
        }
        socket.receive(["type": "response.done", "response": ["status": "completed", "output": .array(output)]])
    }
}

@MainActor
func runVoiceSessionTests() async -> Int {
    var passed = 0

    // A spoken turn carries the screen along; silence before it sends nothing
    do {
        let frames = FakeFrameSession()
        let talk = await Conversation(screen: frames)
        await talk.connect()
        talk.audio.silence(milliseconds: 1000)
        await talk.say()
        await eventually("screenshot sent") { talk.socket.types.contains("conversation.item.create") }
        let appended = talk.socket.types.filter { $0 == "input_audio_buffer.append" }.count
        assertEqual((60...95).contains(appended), true, "speech, pre-roll and hangover only (\(appended) chunks)")
        let image = talk.socket.sent.compactMap { $0["item"]?["content"]?.arrayValue?[0]["image_url"]?.stringValue }.first
        assertEqual(image?.hasPrefix("data:image/jpeg;base64,"), true, "image item")
        await talk.session.stop()
        await eventually("ended by the user") { talk.ending == .some(nil) }
        assertEqual(talk.audio.stopped && talk.socket.closed, true, "microphone and socket released")
        for _ in 0..<200 where !(await frames.stopped) { try? await Task.sleep(for: .milliseconds(5)) }
        assertEqual(await frames.stopped, true, "screen capture released")
        passed += 1
    }

    // Talking over the reply stops it at once, and audio already on its way stays silent
    do {
        let talk = await Conversation()
        await talk.connect()
        await talk.say()
        talk.socket.receive(["type": "response.created"])
        talk.socket.receive(["type": "response.output_audio.delta", "delta": "AQI=", "item_id": "item1"])
        await eventually("speaking") { talk.phase == .speaking }
        talk.audio.speak(milliseconds: 300, dBFS: -15)
        await eventually("playback cut") { talk.audio.interruptions == 1 }
        await eventually("server told") { talk.socket.types.contains("conversation.item.truncate") }
        assertEqual(talk.socket.types.contains("response.cancel"), true, "generation cancelled")
        talk.socket.receive(["type": "response.output_audio.delta", "delta": "AwQ=", "item_id": "item1"])
        talk.socket.receive(["type": "response.done", "response": ["status": "cancelled"]])
        talk.socket.receive(["type": "response.created"])
        talk.socket.receive(["type": "response.output_audio.delta", "delta": "BQY=", "item_id": "item2"])
        await eventually("next reply plays") { talk.audio.played.count == 2 }
        assertEqual(talk.audio.played, [Data([1, 2]), Data([5, 6])], "late audio of the interrupted reply dropped")
        await talk.session.stop()
        passed += 1
    }

    // On speakers without echo cancellation the assistant must not interrupt itself, but a loud user can
    do {
        let talk = await Conversation()
        talk.audio.hasHardwareEchoCancellation = false
        await talk.connect()
        await talk.say()
        talk.reply()
        await eventually("speaking") { talk.phase == .speaking }
        talk.socket.forget()
        for level in [-24.0, -30, -22, -26, -23, -28] { talk.audio.speak(milliseconds: 500, dBFS: level) }
        try? await Task.sleep(for: .milliseconds(60))
        assertEqual(talk.audio.interruptions, 0, "own voice does not interrupt")
        assertEqual(talk.socket.types.contains("input_audio_buffer.append"), false, "own voice is not uploaded")
        talk.audio.speak(milliseconds: 400, dBFS: -9)
        await eventually("loud user gets through") { talk.audio.interruptions == 1 }
        await talk.session.stop()
        passed += 1
    }

    // Spoken request → task → one spoken result; no self-triggered follow-up task
    do {
        let talk = await Conversation()
        await talk.connect()
        await talk.say()
        talk.socket.forget()
        talk.reply(callingTool: "打开备忘录")
        await eventually("task started") { talk.commands == [.startTask(goal: "打开备忘录")] }
        await eventually("tool answered") { talk.socket.sent.contains { $0["item"]?["type"] == "function_call_output" } }
        assertEqual(talk.socket.types.contains("response.create"), false, "already said OK, so no second acknowledgement")

        talk.session.taskPhaseChanged(.observing("看屏"))
        talk.session.taskPhaseChanged(.completed("备忘录已打开"))
        try? await Task.sleep(for: .milliseconds(60))
        assertEqual(talk.socket.types.contains("response.create"), false, "result waits until playback ends")
        talk.audio.finishPlayback()
        await eventually("result announced") { talk.socket.types.contains("response.create") }
        let update = talk.socket.sent.compactMap { $0["item"]?["content"]?.arrayValue?[0]["text"]?.stringValue }.last
        assertEqual(update, "<task_update>任务结束：备忘录已打开</task_update>", "result text")

        talk.socket.forget()
        talk.reply(callingTool: "删除所有备忘录")
        await eventually("refused") { talk.socket.sent.contains { $0["item"]?["type"] == "function_call_output" } }
        assertEqual(talk.commands.count, 1, "a task needs the user to speak first")
        await talk.session.stop()
        passed += 1
    }

    // Written replies: never a sound, not even for results; only a request that failed is answered
    do {
        let talk = await Conversation(.gemini, replies: .text)
        talk.socket.receive(["setupComplete": [:]])
        await eventually("listening") { talk.phase == .listening }
        await talk.say()
        talk.socket.receive(["serverContent": [
            "modelTurn": ["parts": [["inlineData": ["data": "AQI="]]]], "outputTranscription": ["text": "在右上角"]
        ]])
        await eventually("text delivered") {
            talk.updates.values.contains { if case .caption(let caption) = $0 { caption.assistant == "在右上角" } else { false } }
        }
        await eventually("listens again as soon as there is text") { talk.phase == .listening }
        assertEqual(talk.audio.played, [], "audio dropped")
        talk.socket.receive(["serverContent": ["turnComplete": true]])

        talk.socket.forget()
        talk.session.taskPhaseChanged(.completed("已打开"))
        await eventually("model informed") { !talk.socket.sent.isEmpty }
        assertEqual(talk.socket.sent[0]["clientContent"]?["turnComplete"], false, "without asking for a comment")
        talk.session.taskPhaseChanged(.awaitingHighRiskConfirmation(actionLabel: "发送", reason: "r"))
        await eventually("informed again") { talk.socket.sent.count == 2 }
        assertEqual(talk.socket.sent[1]["clientContent"]?["turnComplete"], false, "the island asks, not the model")

        for (succeeded, scheduling) in [(true, "SILENT"), (false, "WHEN_IDLE")] {
            await talk.say()
            talk.result = VoiceCommandResult(succeeded: succeeded, message: "m")
            talk.socket.forget()
            talk.socket.receive(["toolCall": ["functionCalls": [["id": "c", "name": "control_computer", "args": ["goal": "打开备忘录"]]]]])
            func response() -> JSONValue? {
                talk.socket.sent.lazy.compactMap { $0["toolResponse"]?["functionResponses"]?.arrayValue?.first }.first
            }
            await eventually("tool answered") { response() != nil }
            assertEqual(response()?["scheduling"]?.stringValue, scheduling, "started: \(succeeded)")
        }
        await talk.session.stop()
        passed += 1
    }

    // A pending confirmation is announced, and dropped again once answered
    do {
        let talk = await Conversation()
        await talk.connect()
        talk.session.taskPhaseChanged(.awaitingHighRiskConfirmation(actionLabel: "点击发送", reason: "会发出消息"))
        await eventually("asks for the click") { talk.socket.types.contains("response.create") }
        talk.socket.forget()
        talk.socket.receive(["type": "response.created"])
        talk.socket.receive(["type": "response.output_audio.delta", "delta": "AQI=", "item_id": "i"])
        await eventually("speaking") { talk.phase == .speaking }
        talk.session.taskPhaseChanged(.awaitingHighRiskConfirmation(actionLabel: "点击删除", reason: "r"))
        talk.session.taskPhaseChanged(.executing("点击删除"))
        talk.socket.receive(["type": "response.done", "response": ["status": "completed"]])
        talk.audio.finishPlayback()
        await eventually("quiet") { talk.phase == .listening }
        assertEqual(talk.socket.sent.isEmpty, true, "answered confirmation is not announced late")
        await talk.session.stop()
        passed += 1
    }

    // Connection: resumes after a drop, gives up on a bad key, never shows the key
    do {
        let gemini = await Conversation(.gemini)
        assertEqual(gemini.socket.sent.first?["setup"]?["model"], "models/gemini-live-1", "Gemini setup goes first")
        let told = gemini.socket.sent.first?["setup"]?["systemInstruction"]?["parts"]?.arrayValue?.first?["text"]?.stringValue
        assertEqual(told?.contains("Antigravity（反重力）"), true, "the model knows the user's apps")
        gemini.socket.receive(["setupComplete": [:]])
        gemini.socket.receive(["sessionResumptionUpdate": ["resumable": true, "newHandle": "h1"]])
        await eventually("listening") { gemini.phase == .listening }
        gemini.socket.drop(RealtimeCloseInfo(closeCode: 1006, reason: "lost"))
        await eventually("reconnected") { gemini.rack.sockets.count == 2 && !gemini.socket.sent.isEmpty }
        assertEqual(gemini.socket.sent[0]["setup"]?["sessionResumption"]?["handle"], "h1", "conversation resumed")
        await gemini.session.stop()

        let rejected = await Conversation()
        rejected.socket.receive(["type": "error", "error": ["message": "Incorrect API key provided: test-key"]])
        await eventually("ended") { rejected.ending != nil }
        let message = (rejected.ending ?? nil) ?? ""
        assertEqual(message.contains("API Key") && !message.contains("test-key"), true, "clear message without the key")
        assertEqual(rejected.rack.sockets.count, 1, "no pointless retry")
        passed += 1
    }

    // A forgotten conversation hangs up, but not while a task is running
    do {
        var timing = VoiceSession.Timing()
        timing.idleLimit = .milliseconds(150)
        timing.tick = .milliseconds(20)
        let talk = await Conversation(timing: timing)
        await talk.connect()
        talk.session.taskPhaseChanged(.observing("看屏"))
        try? await Task.sleep(for: .milliseconds(350))
        assertEqual(talk.ending == nil, true, "stays while the task runs")
        talk.session.taskPhaseChanged(.takenOver("Esc"))
        await eventually("hangs up when idle") { talk.ending != nil }
        assertEqual(talk.audio.stopped, true, "microphone released")
        passed += 1
    }
    return passed
}
