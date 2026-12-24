import CoreGraphics
import Foundation
import YuanshuCore

func runWrittenReplyTests() -> Int {
    var passed = 0

    // Typing: whole characters in order, streamed text continues, a new answer starts over
    do {
        var text = TypedText()
        assertEqual(text.update("点右上角👩‍💻"), true, "first text")
        assertEqual(text.shown, "", "nothing before the first moment")
        text.advance(by: 0.06)
        assertEqual(text.shown, "点右", "character by character")
        assertEqual(text.update("点右上角👩‍💻再选外观"), false, "more of the same answer")
        assertEqual(text.shown, "点右", "keeps its place")
        for _ in 0..<60 { text.advance(by: 1.0 / 30) }
        assertEqual(text.isDone && text.shown == text.full, true, "all of it")
        assertEqual(text.update("不是"), true, "another answer")
        assertEqual(text.shown, "", "from the start")

        var long = TypedText()
        _ = long.update(String(repeating: "字", count: 400))
        for _ in 0..<120 { long.advance(by: 1.0 / 30) }
        assertEqual(long.isDone, true, "a long answer is written within 4 s")
        assertEqual(long.readingTime > text.readingTime && long.readingTime <= .seconds(25), true, "longer text stays longer")
        passed += 1
    }

    // Position: beside the pointer, always completely on screen, growing away from the pointer
    do {
        let area = CGRect(x: -1920, y: 40, width: 1920, height: 1000)
        let size = CGSize(width: 440, height: 340)
        let open = OverlayGeometry.noteLayout(pointer: CGPoint(x: -1500, y: 900), maxSize: size, area: area)
        assertEqual(open, OverlayGeometry.noteLayout(pointer: CGPoint(x: -1500, y: 900), maxSize: size, area: area), "stable")
        assertEqual(open.growsLeft || open.growsUp, false, "right and below when there is room")
        assertEqual(open.frame.minX > -1500 && open.frame.maxY < 900, true, "does not cover the pointer")
        let corner = OverlayGeometry.noteLayout(pointer: CGPoint(x: -20, y: 60), maxSize: size, area: area)
        assertEqual(corner.growsLeft && corner.growsUp, true, "flips in the bottom right corner")
        for x in stride(from: -1920.0, through: 0, by: 160) {
            for y in stride(from: 40.0, through: 1040, by: 100) {
                let frame = OverlayGeometry.noteLayout(pointer: CGPoint(x: x, y: y), maxSize: size, area: area).frame
                assertEqual(area.contains(frame), true, "on screen for \(x),\(y)")
            }
        }
        passed += 1
    }

    // Written replies are the default, also for settings saved before the choice existed
    do {
        let old = try? JSONDecoder().decode(VoiceConfiguration.self, from: Data(#"{"vendor":"gemini","model":"x","sharesScreen":true,"endpoint":""}"#.utf8))
        assertEqual(old?.replyStyle, .text, "older settings")
        let spoken = VoiceConfiguration(vendor: .openai, replyStyle: .voice)
        assertEqual(try? JSONDecoder().decode(VoiceConfiguration.self, from: JSONEncoder().encode(spoken)), spoken, "choice is saved")

        let wire = RealtimeVendor.openai.makeWire(model: "m")
        func modality(_ style: ReplyStyle) -> JSONValue? {
            wire.setupMessage(RealtimeSetup(instructions: "", tools: [], replyStyle: style))["session"]?["output_modalities"]
        }
        assertEqual(modality(.text), ["text"], "no speech is generated at all")
        assertEqual(modality(.voice), ["audio"], "speech on request")
        assertEqual(wire.decode(["type": "response.output_text.delta", "delta": "好"]), [.assistantTranscript("好")], "text reply")
        passed += 1
    }
    return passed
}
