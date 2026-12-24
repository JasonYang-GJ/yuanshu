import AppKit
import Foundation
import YuanshuCore

@MainActor
func runLocalToolTests() -> Int {
    var passed = 0

    // App names: aliases, the app's own Chinese names, subfolders; near misses are only suggested
    do {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("yuanshu-apps-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        func makeApp(_ path: String, info: [String: String] = [:], strings: [String: String]? = nil, table: [String: Any]? = nil) {
            let contents = root.appendingPathComponent("\(path).app/Contents")
            let localized = contents.appendingPathComponent("Resources/zh-Hans.lproj")
            func write(_ value: Any, _ url: URL) {
                try? PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: url)
            }
            try? FileManager.default.createDirectory(at: localized, withIntermediateDirectories: true)
            write(info, contents.appendingPathComponent("Info.plist"))
            if let strings { write(strings, localized.appendingPathComponent("InfoPlist.strings")) }
            if let table { write(table, contents.appendingPathComponent("Resources/InfoPlist.loctable")) }
        }
        makeApp("WeChat")
        makeApp("企业微信")
        makeApp("Notes")
        makeApp("Google Chrome")
        makeApp("Utilities/Terminal")
        makeApp("Acme", strings: ["CFBundleDisplayName": "极品记账"])
        makeApp("Vendor/Paint", table: ["zh_CN": ["CFBundleName": "画板"]])
        makeApp("Internal", info: ["CFBundleDisplayName": "Super Editor"])
        let catalog = AppCatalog(directories: [root])
        func found(_ name: String) -> String? { catalog.find(name)?.deletingPathExtension().lastPathComponent }

        let expected = [
            "微信": "WeChat", "备忘录": "Notes", "谷歌浏览器": "Google Chrome", "浏览器": "Google Chrome",
            "终端": "Terminal", "企业微信": "企业微信", " wechat.app ": "WeChat", "google chrome": "Google Chrome",
            "极品记账": "Acme", "画板": "Paint", "super editor": "Internal"
        ]
        for (name, app) in expected { assertEqual(found(name), app, "find \(name)") }
        assertEqual(found("../Notes"), nil, "names are not paths")
        assertEqual(found("Chro"), nil, "a partial name never launches anything")
        assertEqual(catalog.suggestions(for: "Chro"), ["Google Chrome"], "but it is suggested")
        try? FileManager.default.removeItem(at: root.appendingPathComponent("WeChat.app"))
        assertEqual(found("微信"), nil, "WeCom does not stand in for WeChat")
        passed += 1
    }

    // Only complete web addresses can be opened
    do {
        for good in ["https://www.apple.com", "http://localhost:3000/a?b=1", " HTTPS://Example.com/路径 "] {
            assertEqual(WebLink.parse(good) != nil, true, "allow \(good)")
        }
        for bad in ["file:///etc/passwd", "javascript:alert(1)", "x-apple.systempreferences:com.apple.preference.security",
                    "ftp://a.com", "www.apple.com", "https://", "https://bank.com@evil.com", "https://u:p@a.com", ""] {
            assertEqual(WebLink.parse(bad) == nil, true, "refuse \(bad)")
        }
        let input = InputController(pasteboard: NSPasteboard(name: .init("yuanshu-test-\(UUID().uuidString)")))
        assertEqual((try? input.openURL("file:///etc/passwd")) == nil, true, "input layer refuses on its own as well")
        passed += 1
    }

    // Guardrail: blocked schemes beat every other rule, existing rules reach the new actions
    do {
        let guardrail = RiskGuardrail()
        func risk(_ action: PlannedDesktopAction, _ context: RiskContext = RiskContext()) -> ActionRiskLevel {
            guardrail.evaluate(action, context: context).level
        }
        func link(_ url: String?) -> PlannedDesktopAction { PlannedDesktopAction(kind: .openURL, label: "打开网页", reason: "", url: url) }
        assertEqual(risk(link("https://paypal.com/")), .low, "visiting a site is not paying")
        assertEqual(risk(link("https://shop.com/checkout?id=1")), .high, "checkout page")
        assertEqual(risk(link("file:///etc/passwd")), .blocked, "file URL")
        assertEqual(risk(link(nil)), .blocked, "missing URL")

        func write(_ text: String) -> PlannedDesktopAction { PlannedDesktopAction(kind: .clipboardWrite, label: "写入", reason: "", text: text) }
        assertEqual(risk(write("今天天气不错")), .low, "ordinary text")
        assertEqual(risk(write("sudo rm -rf /")), .high, "the clipboard is no way around the typing rules")
        let read = PlannedDesktopAction(kind: .clipboardRead, label: "读取", reason: "")
        assertEqual(risk(read), .high, "unexpected read")
        assertEqual(risk(read, RiskContext(taskUsesClipboard: true)), .low, "expected read")
        let paste = PlannedDesktopAction(kind: .key, label: "粘贴", reason: "", keys: ["cmd", "v"])
        assertEqual(risk(paste, RiskContext(focusIsSecureField: true)), .high, "pasting into a password field")
        assertEqual(risk(paste), .low, "ordinary paste")
        passed += 1
    }

    // Clipboard: exact round trip, nothing concealed leaves it
    do {
        let pasteboard = NSPasteboard(name: .init("yuanshu-test-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let input = InputController(pasteboard: pasteboard)
        let text = String(repeating: "func 你好() {\n\treturn \"👩‍💻 “引号”\"\n}\n", count: 500)
        try? input.writeClipboard(text)
        assertEqual(try? input.readClipboard(), text, "lossless")
        pasteboard.clearContents()
        assertEqual((try? input.readClipboard()) == nil, true, "empty clipboard is an error")
        pasteboard.setString("hunter2", forType: .string)
        pasteboard.setString("", forType: .init("org.nspasteboard.ConcealedType"))
        assertEqual((try? input.readClipboard()) == nil, true, "password manager content stays private")
        passed += 1
    }

    // JSON planner syntax for the new actions
    do {
        let plan = try? HttpVisionPlannerProvider.parsePlannerResponse(from: """
        {"thought":"","spokenSummary":"","isComplete":false,"actions":[
          {"kind":"open_url","label":"打开","reason":"","url":"https://a.com"},
          {"kind":"clipboard_write","label":"写入","reason":"","text":"长文"},
          {"kind":"clipboard_read","label":"读取","reason":""}]}
        """)
        assertEqual(plan?.actions.map(\.kind), [.openURL, .clipboardWrite, .clipboardRead], "kinds")
        assertEqual(plan?.actions.first?.url, "https://a.com", "url")
        assertEqual(plan?.actions[1].text, "长文", "text")
        passed += 1
    }

    // Launch guidance and the Keychain slip
    do {
        let nothing = MacPermissionStatus(screenRecording: false, accessibility: false)
        let all = MacPermissionStatus(screenRecording: true, accessibility: true)
        assertEqual(SetupItem.missing(provider: .claude, hasKey: false, permissions: nothing), [.apiKey(.claude), .screenRecording, .accessibility], "fresh Mac")
        assertEqual(SetupItem.missing(provider: .claude, hasKey: true, permissions: all), [], "quiet when complete")

        let keychain = KeychainStore(service: "com.yuanshu.mac.tests.\(UUID().uuidString)")
        defer { try? keychain.deleteKey(for: .qwen) }
        do {
            try keychain.saveKey(" k1 ", for: .qwen)
            assertEqual((try? keychain.saveKey("  ", for: .qwen)) == nil, true, "blank key rejected")
            assertEqual(keychain.loadKey(for: .qwen), "k1", "saved key survives")
            try keychain.deleteKey(for: .qwen)
            assertEqual(keychain.hasKey(for: .qwen), false, "explicit removal works")
        } catch {
            fputs("FAIL: keychain \(error)\n", stderr)
            exit(1)
        }
        passed += 1
    }
    return passed
}

@MainActor
func runConnectionTests() async -> Int {
    var passed = 0

    // Main model: the request mirrors a real one, and every failure explains itself
    do {
        func test(_ provider: ProviderKind, status: Int, body: String = "{}") async -> ConnectionReport {
            StubURLProtocol.reset(responses: [body], status: status)
            return await ConnectionTester.testPlanner(
                config: ProviderConfiguration(provider: provider, endpoint: "https://stub.test/v1"),
                apiKey: "sk-secret",
                session: StubURLProtocol.makeSession()
            )
        }
        for provider in [ProviderKind.claude, .qwen] {
            assertEqual(await test(provider, status: 200).succeeded, true, "\(provider) works")
            let sent = String(decoding: (try? StubURLProtocol.bodies[0].encoded()) ?? Data(), as: UTF8.self)
            assertEqual(sent.contains("image"), true, "checks that the model can see")
        }
        let expected: [(Int, String, String)] = [
            (401, "{}", "拒绝了 API Key"), (404, "{}", "找不到模型"), (429, "{}", "额度不足"), (503, "{}", "暂时不可用"),
            (400, #"{"error":{"message":"image_url is not supported"}}"#, "不能看图"),
            (400, #"[{"error":{"code":400,"message":"Please pass a valid API key"}}]"#, "拒绝了 API Key"),
            (400, #"{"error":{"message":"bad sk-secret"}}"#, "请求被拒绝")
        ]
        for (status, body, text) in expected {
            let report = await test(.deepseek, status: status, body: body)
            assertEqual(report.succeeded, false, "HTTP \(status) fails")
            assertEqual(report.message.contains(text), true, "HTTP \(status): \(report.message)")
            assertEqual(report.message.contains("sk-secret"), false, "key never shown")
        }
        passed += 1
    }

    // Voice: succeeds only once the server accepts the setup
    do {
        func test(_ vendor: RealtimeVendor, endpoint: String = "", timeout: Duration = .seconds(5), _ serve: @escaping @Sendable (FakeSocket) async -> Void) async -> ConnectionReport {
            let rack = SocketRack()
            let server = Task {
                while rack.sockets.isEmpty { try? await Task.sleep(for: .milliseconds(2)) }
                try? await Task.sleep(for: .milliseconds(20))
                await serve(rack.sockets[0])
            }
            defer { server.cancel() }
            let report = await ConnectionTester.testVoice(
                configuration: VoiceConfiguration(vendor: vendor, endpoint: endpoint),
                apiKey: "sk-secret", timeout: timeout, makeSocket: { rack.make() }
            )
            if let socket = rack.sockets.first { assertEqual(socket.closed, true, "hangs up afterwards") }
            return report
        }
        let openAI = await test(.openai) { socket in
            socket.receive(["type": "session.created"])
            while !socket.types.contains("session.update") { try? await Task.sleep(for: .milliseconds(2)) }
            socket.receive(["type": "session.updated"])
        }
        assertEqual(openAI.succeeded, true, "OpenAI: \(openAI.message)")
        let gemini = await test(.gemini) { $0.receive(["setupComplete": [:]]) }
        assertEqual(gemini.succeeded, true, "Gemini")
        let rejected = await test(.gemini) { $0.drop(RealtimeCloseInfo(closeCode: 1007, reason: "API key not valid.")) }
        assertEqual(rejected.message.contains("拒绝了 API Key"), true, "bad key")
        let silent = await test(.openai, timeout: .milliseconds(80)) { _ in }
        assertEqual(silent.message.contains("超时"), true, "timeout")
        let plain = await test(.openai, endpoint: "ws://relay.example.com/v1") { _ in }
        assertEqual(plain.message.contains("不加密"), true, "unencrypted relay refused before sending the key")
        passed += 1
    }

    // Custom address: used as given, saved, and absent from older settings
    do {
        func url(_ configuration: VoiceConfiguration) -> String? { try? configuration.makeWire().request(apiKey: "k").url?.absoluteString }
        assertEqual(
            url(VoiceConfiguration(vendor: .openai, model: "m", endpoint: " wss://relay.example.com/rt?tenant=1&model=old ")),
            "wss://relay.example.com/rt?tenant=1&model=m", "relay parameters kept, model replaced"
        )
        assertEqual(url(VoiceConfiguration(vendor: .gemini, endpoint: "ws://127.0.0.1:9000/live")), "ws://127.0.0.1:9000/live", "local relay")
        assertEqual(url(VoiceConfiguration(vendor: .openai, model: "m", endpoint: "  ")), "wss://api.openai.com/v1/realtime?model=m", "blank means official")
        assertEqual(url(VoiceConfiguration(endpoint: "https://relay.example.com")), nil, "wrong scheme")

        let old = try? JSONDecoder().decode(VoiceConfiguration.self, from: Data(#"{"vendor":"gemini","model":"x","sharesScreen":false}"#.utf8))
        assertEqual(old, VoiceConfiguration(vendor: .gemini, model: "x", sharesScreen: false), "older settings still load")
        passed += 1
    }
    return passed
}
