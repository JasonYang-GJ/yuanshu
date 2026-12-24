import Foundation
import YuanshuCore

/// Replies in order, repeating the last one, and remembers what it was told.
private actor ScriptedPlanner: DesktopPlannerProvider {
    private var replies: [String]
    private(set) var requests: [PlannerRequest] = []

    init(_ replies: [String]) { self.replies = replies }

    func planNextStep(_ request: PlannerRequest) async throws -> PlannerStepResponse {
        requests.append(request)
        let reply = replies.count > 1 ? replies.removeFirst() : replies[0]
        return try HttpVisionPlannerProvider.parsePlannerResponse(from: reply)
    }
}

private func jsonPlan(_ actions: String, complete: Bool = false, summary: String = "好了") -> String {
    #"{"spokenSummary":"\#(summary)","isComplete":\#(complete),"actions":[\#(actions)]}"#
}

@MainActor
func runQuickCommandTests() async -> Int {
    var passed = 0
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("yuanshu-quick-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    for app in ["Notes", "Music", "WeChat", "ChatGPT", "System Settings", "Google Chrome"] {
        try? FileManager.default.createDirectory(at: root.appendingPathComponent("\(app).app/Contents"), withIntermediateDirectories: true)
    }
    let catalog = AppCatalog(directories: [root])
    func parse(_ goal: String) -> QuickCommand? { QuickCommand.parse(goal, catalog: catalog) }

    // A search or page in a named browser is a single step
    do {
        let song = "https://www.bing.com/search?q=" + "最近流行的歌".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        for goal in ["打开谷歌浏览器，给我搜索最近流行的歌", "打开谷歌浏览器给我搜索最近流行的歌", "打开Google Chrome并搜索最近流行的歌", "用谷歌浏览器搜索最近流行的歌",
                     "在Chrome里搜索最近流行的歌", "在 Google Chrome 搜索最近流行的歌", "帮我打开谷歌游览器，然后帮我搜一下最近流行的歌"] {
            assertEqual(parse(goal)?.action.url, song, goal)
            assertEqual(parse(goal)?.action.appName, "Google Chrome", goal)
            assertEqual(parse(goal)?.finishesTask, true, goal)
        }
        assertEqual(parse("打开浏览器搜索最近流行的歌")?.action.appName, nil, "default browser")
        assertEqual(parse("打开浏览器搜索最近流行的歌")?.action.url, song, "default browser")
        assertEqual(parse("用Chrome打开B站")?.action.url, "https://www.bilibili.com", "a page")
        assertEqual(parse("打开谷歌浏览器，在B站搜索周杰伦")?.action.url?.hasPrefix("https://search.bilibili.com"), true, "search on a site")
        for goal in ["打开谷歌浏览器，搜索最近流行的歌，然后播放第一个", "打开谷歌浏览器，登录我的邮箱"] {
            assertEqual(parse(goal)?.finishesTask, false, "only a head start: \(goal)")
            assertEqual(parse(goal)?.action.kind, .openApp, goal)
        }
        assertEqual(parse("在微信搜索张三"), nil, "not the web")
        passed += 1
    }

    // Names the way speech recognition writes them: hyphens, spaces, homophones, one wrong letter
    do {
        let apps = root.appendingPathComponent("misheard")
        for app in ["Antigravity", "WorkBuddy AI", "Notes", "Podcasts", "Photo Editor 2025", "Photo Editor 2026", "Calculator"] {
            try? FileManager.default.createDirectory(at: apps.appendingPathComponent("\(app).app/Contents"), withIntermediateDirectories: true)
        }
        let podcasts = apps.appendingPathComponent("Podcasts.app/Contents/Info.plist")
        try? PropertyListSerialization.data(fromPropertyList: ["CFBundleDisplayName": "播客"], format: .xml, options: 0).write(to: podcasts)
        let catalog = AppCatalog(directories: [apps])
        func opened(_ goal: String) -> String? {
            QuickCommand.parse(goal, catalog: catalog)?.action.appName.flatMap(catalog.find)?.deletingPathExtension().lastPathComponent
        }
        for goal in ["打开反重力", "打开反中立", "打开反重利这个软件", "打开 antigravity", "打开 Anti-Gravity。", "打开 anti gravity",
                     "打开 Anti\u{2011}Gravity 应用", "打开 antigravety", "把反中立打开"] {
            assertEqual(opened(goal), "Antigravity", goal)
        }
        assertEqual(opened("打开 work buddy"), "WorkBuddy AI", "first words of a name")
        assertEqual(opened("打开被忘录"), "Notes", "homophone of a system app")
        assertEqual(QuickCommand.parse("打开反中立，新建一个项目", catalog: catalog)?.finishesTask, false, "the rest is for the model")
        for goal in ["打开博客", "打开 photo editor", "打开 work", "打开 Photo Editor 2027", "打开 gravity", "打开反作用力", "打开计算机"] {
            assertEqual(opened(goal), nil, "no guessing: \(goal)")
        }
        let names = catalog.spokenNames()
        assertEqual(names.contains("Antigravity（反重力）") && names.contains("Podcasts（播客）"), true, "names for the voice model: \(names)")
        passed += 1
    }

    // Plain requests are understood completely, however politely they are put
    do {
        let bilibili = "https://www.bilibili.com"
        for goal in ["打开哔哩哔哩", "打开哔哩哔哩这个软件", "帮我打开一下B站。", "请帮我打开 bilibili 吧", "能不能打开B站？", "你可以帮我打开哔哩哔哩吗",
                     "把B站打开一下", "打开哔哩哔哩官网", "打开「哔哩哔哩」", "用浏览器打开哔哩哔哩（Bilibili）网站", "打开浏览器，访问B站"] {
            assertEqual(parse(goal)?.action.url, bilibili, goal)
            assertEqual(parse(goal)?.finishesTask, true, goal)
        }
        for (goal, app) in ["打开备忘录": "备忘录", "启动微信": "微信", "打开Google Chrome": "Google Chrome", "切换到 ChatGPT": "ChatGPT", "打开系统设置": "系统设置", "打开浏览器": "浏览器"] {
            assertEqual(parse(goal)?.action.appName, app, goal)
            assertEqual(parse(goal)?.finishesTask, true, goal)
        }
        assertEqual(parse("打开ChatGPT网页版")?.action.url, "https://chatgpt.com", "website on request, although the app is installed")
        assertEqual(parse("打开 github.com/apple/swift")?.action.url, "https://github.com/apple/swift", "typed address")
        assertEqual(parse("打开https://example.org/a?b=1")?.action.url, "https://example.org/a?b=1", "full address")
        passed += 1
    }

    // Searches, with everything special in the words encoded
    do {
        let expected = [
            "搜一下今天天气": "https://www.bing.com/search?q=%E4%BB%8A%E5%A4%A9%E5%A4%A9%E6%B0%94",
            "在B站搜索猫": "https://search.bilibili.com/all?keyword=%E7%8C%AB",
            "打开哔哩哔哩，搜索猫": "https://search.bilibili.com/all?keyword=%E7%8C%AB",
            "百度一下C++&Go": "https://www.baidu.com/s?wd=C%2B%2B%26Go",
            "用谷歌搜索 swift": "https://www.google.com/search?q=swift",
            "去淘宝上搜键盘": "https://s.taobao.com/search?q=%E9%94%AE%E7%9B%98"
        ]
        for (goal, address) in expected { assertEqual(parse(goal)?.action.url, address, goal) }
        passed += 1
    }

    // Anything not fully understood goes to the model
    do {
        for goal in ["不要打开微信", "别打开B站", "怎么打开微信", "打开微信在哪", "暗黑模式在哪？", "打开暗黑模式", "打开这个文件", "打开设置", "打开readme.md",
                     "打开file:///etc/passwd", "打开音乐播放器", "打开音乐文件夹", "B站是什么", "关闭微信", "搜索按钮在哪", "搜索框怎么用", "搜一下桌面上的文件",
                     "搜索这个词", "在B站搜索猫然后播放第一个", "在微信里搜张三", "用浏览器打开刚才的链接", "打开第一个（最大的）", "打开", "搜索", "你好", ""] {
            assertEqual(parse(goal), nil, "left to the model: \(goal)")
        }
        passed += 1
    }

    // More than opening: the app comes up first, the model does the rest
    do {
        for (goal, app) in ["打开备忘录写一句今天的安排": "备忘录", "打开微信，给张三发消息": "微信", "打开音乐播放周杰伦": "音乐"] {
            assertEqual(parse(goal)?.action.appName, app, goal)
            assertEqual(parse(goal)?.finishesTask, false, goal)
        }
        let harness = Harness()
        let model = ScriptedPlanner([jsonPlan(#"{"kind":"type","label":"输入","text":"开会"}"#, complete: true)])
        harness.orchestrator.start(goal: "打开备忘录写开会", headStart: parse("打开备忘录写开会"), provider: model)
        await harness.waitForEnd()
        assertEqual(harness.input.log, ["open 备忘录", "type 开会"], "in this order")
        assertEqual(await model.requests.count, 1, "one round trip for the whole task")
        assertEqual(await model.requests.first?.userGoal.contains("已打开备忘录"), true, "the model knows")

        let blind = Harness()
        blind.orchestrator.start(goal: "打开备忘录写开会", canAct: false, headStart: parse("打开备忘录写开会"), provider: model)
        await blind.waitForEnd()
        assertEqual(blind.input.log, [], "no head start for a task that cannot be finished")
        passed += 1
    }

    // Running a quick command: no screenshot, no model, nothing left behind; risky words still ask
    do {
        let harness = Harness()
        guard let command = parse("打开哔哩哔哩") else { fail("not parsed") }
        let start = ContinuousClock.now
        harness.orchestrator.start(command)
        await harness.waitForEnd()
        assertEqual(harness.input.log, ["url https://www.bilibili.com"], "opened")
        assertEqual(ContinuousClock.now - start < .milliseconds(200), true, "at once")
        assertEqual(harness.phases.last, .completed("这台 Mac 没装哔哩哔哩客户端，已打开网页版"), "says what happened")

        let risky = Harness()
        risky.onConfirm = false
        guard let search = parse("搜索怎么删除分区") else { fail("not parsed") }
        risky.orchestrator.start(search)
        await risky.waitForEnd()
        assertEqual(risky.confirmations, 1, "the guardrail applies here too")
        assertEqual(risky.input.log, [], "declined")
        passed += 1
    }

    // A failed step no longer ends the task: website instead of app, then the model's next idea
    do {
        let open = #"{"kind":"open_app","label":"打开哔哩哔哩","appName":"哔哩哔哩"}"#
        let site = Harness()
        site.input.missingApps = ["哔哩哔哩"]
        await site.run([], provider: ScriptedPlanner([jsonPlan(open, complete: true)]))
        assertEqual(site.input.log, ["url https://www.bilibili.com"], "falls back to the website")
        assertEqual(site.phases.last, .completed("好了"), "done")

        let retry = Harness()
        retry.input.missingApps = ["某应用"]
        let model = ScriptedPlanner([
            jsonPlan(#"{"kind":"open_app","label":"打开某应用","appName":"某应用"},{"kind":"key","label":"回车","keys":["enter"]}"#, complete: true),
            jsonPlan(#"{"kind":"open_url","label":"打开网页","url":"https://a.com"}"#, complete: true)
        ])
        await retry.run([], provider: model)
        assertEqual(retry.input.log, ["url https://a.com"], "rest of the failed plan skipped, second idea works")
        assertEqual(await model.requests.last?.historySummaries.last?.contains("未在本机找到应用"), true, "told why")

        let hopeless = Harness()
        hopeless.input.missingApps = ["某应用"]
        let stubborn = ScriptedPlanner([jsonPlan(#"{"kind":"open_app","label":"打开某应用","appName":"某应用"}"#)])
        await hopeless.run([], provider: stubborn)
        assertEqual(await stubborn.requests.count, 3, "gives up after three failures in a row")
        if case .failed? = hopeless.phases.last {} else { fail("expected a failure, got \(hopeless.phases)") }
        passed += 1
    }

    // The next screenshot waits for the opened app to come to the front, but not forever
    do {
        let plans = [jsonPlan(#"{"kind":"open_app","label":"打开","appName":"备忘录"}"#), jsonPlan("", complete: true)]
        let harness = Harness(launchTimeout: .milliseconds(120))
        harness.input.openedBundleID = "com.apple.finder"
        var start = ContinuousClock.now
        await harness.run([], provider: ScriptedPlanner(plans))
        assertEqual(ContinuousClock.now - start < .milliseconds(110), true, "already in front: goes straight on")
        let slow = Harness(launchTimeout: .milliseconds(120))
        slow.input.openedBundleID = "com.apple.Notes"
        start = .now
        await slow.run([], provider: ScriptedPlanner(plans))
        assertEqual(ContinuousClock.now - start >= .milliseconds(120), true, "never in front: waits for the limit")
        assertEqual(slow.phases.last, .completed("好了"), "and still goes on")
        passed += 1
    }
    return passed
}

func runGeminiTests() async -> Int {
    var passed = 0
    func provider(_ model: String, _ kind: ProviderKind = .gemini) -> HttpVisionPlannerProvider {
        HttpVisionPlannerProvider(
            config: ProviderConfiguration(provider: kind, model: model, endpoint: "https://stub.test/v1"),
            apiKey: "sk-secret", session: StubURLProtocol.makeSession()
        )
    }
    func body(_ content: String, finish: String = "stop") -> String {
        let message: JSONValue = ["choices": [["message": ["content": .string(content)], "finish_reason": .string(finish)]]]
        return String(decoding: (try? message.encoded()) ?? Data(), as: UTF8.self)
    }
    let request = PlannerRequest(userGoal: "x", frame: testFrame)
    let good = body(#"{"spokenSummary":"好了","isComplete":true,"actions":[]}"#)

    // Thinks as little as each model allows; other vendors get no such setting
    do {
        for (model, effort) in ["gemini-3.5-flash-lite": "minimal", "gemini-helium": "low", "gemini-3.8-flash": "low", "gemini-2.5-flash": "none"] {
            StubURLProtocol.reset(responses: [good])
            _ = try await provider(model).planNextStep(request)
            assertEqual(StubURLProtocol.bodies[0]["reasoning_effort"]?.stringValue, effort, model)
            assertEqual(StubURLProtocol.bodies[0]["response_format"], ["type": "json_object"], "JSON only")
        }
        StubURLProtocol.reset(responses: [good])
        _ = try await provider("qwen3.7-plus", .qwen).planNextStep(request)
        assertEqual(StubURLProtocol.bodies[0]["reasoning_effort"], nil, "Qwen")
        passed += 1
    } catch { fail("Gemini request: \(error)") }

    // One bad reply or a dropped server does not end the task
    do {
        for bad in [body(#"{"actions":[{"kind":"cli"#), body(#"{"spokenSummary":"好"#, finish: "length"), body("")] {
            StubURLProtocol.reset(responses: [bad, good])
            let plan = try await provider("gemini-helium").planNextStep(request)
            assertEqual(plan.spokenSummary, "好了", "second reply used")
        }
        StubURLProtocol.reset(responses: ["{}", good], statuses: [503])
        assertEqual(try await provider("gemini-helium").planNextStep(request).spokenSummary, "好了", "overloaded once")

        StubURLProtocol.reset(responses: ["{}", good, good], statuses: [400])
        let picky = provider("my-model")
        _ = try await picky.planNextStep(request)
        _ = try await picky.planNextStep(request)
        assertEqual(StubURLProtocol.bodies.map { $0["reasoning_effort"] != nil }, [true, false, false], "refused settings are dropped for good")
        passed += 1
    } catch { fail("Gemini recovery: \(error)") }

    // Errors that remain are explained, without the key, and quota errors are not hammered
    do {
        for (status, text) in [(429, "额度不足"), (404, "找不到模型")] {
            StubURLProtocol.reset(responses: [#"{"error":{"message":"bad sk-secret"}}"#], statuses: [status])
            do {
                _ = try await provider("gemini-helium").planNextStep(request)
                fail("HTTP \(status) must fail")
            } catch {
                assertEqual(error.localizedDescription.contains(text), true, "HTTP \(status): \(error.localizedDescription)")
                assertEqual(error.localizedDescription.contains("sk-secret"), false, "key never shown")
            }
            assertEqual(StubURLProtocol.bodies.count, 1, "asked once")
        }
        passed += 1
    }

    // Sloppy JSON is read as far as it is safe to
    do {
        let plan = try HttpVisionPlannerProvider.parsePlannerResponse(from: """
        {"actions":[
          {"kind":"doubleClick","label":"a","point":{"x":1,"y":2}},
          {"kind":"openApp","appName":"备忘录"},
          {"kind":"key","keys":"cmd+v"},
          {"kind":"scroll","scrollDeltaY":-240.0},
          {"kind":"click","point":[3,4]},
          {"kind":"fly"},
          {"kind":"click","point":{"x":1,"y":2},"modelMarkedHighRisk":"yes"},
          {"kind":"click","point":{"x":1,"y":2},"modelMarkedHighRisk":null}]}
        """)
        assertEqual(plan.actions.map(\.kind), [.doubleClick, .openApp, .key, .scroll, .click, .unsupported, .click, .click], "kinds")
        assertEqual(plan.actions[2].keys, ["cmd", "v"], "keys written as text")
        assertEqual(plan.actions[3].scrollDeltaY, -240, "number with a decimal point")
        assertEqual(plan.actions[4].point, nil, "an unclear position is not guessed")
        assertEqual(plan.actions[6].modelMarkedHighRisk, true, "a warning in the wrong format still counts")
        assertEqual(plan.actions[7].modelMarkedHighRisk, nil, "no warning")
        assertEqual(plan.isComplete, false, "not finished unless it says so")
        assertEqual((try? HttpVisionPlannerProvider.parsePlannerResponse(from: "{}")) == nil, true, "an empty reply is not a finished task")
        passed += 1
    } catch { fail("tolerant decoding: \(error)") }
    return passed
}
