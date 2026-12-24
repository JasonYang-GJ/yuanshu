import Foundation

/// A request that needs no screenshot and no model: open something, or search the web.
///
/// Deliberately narrow. The whole sentence has to be understood, otherwise `parse` returns nil and
/// the model handles it.
public struct QuickCommand: Sendable, Equatable {
    public let action: PlannedDesktopAction
    /// Shown and spoken when it is done.
    public let summary: String
    /// False when more was asked for: this only gives the model a head start.
    public let finishesTask: Bool

    init(action: PlannedDesktopAction, summary: String, finishesTask: Bool = true) {
        self.action = action
        self.summary = summary
        self.finishesTask = finishesTask
    }

    public static func parse(_ goal: String, catalog: AppCatalog = AppCatalog()) -> QuickCommand? {
        guard goal.count <= 200 else { return nil }
        var text = trimLead(trimEdges(goal))
        // The usual ways to mishear or mistype "浏览器".
        for wrong in ["游览器", "流览器"] { text = text.replacingOccurrences(of: wrong, with: "浏览器") }
        if let search = webSearch(text) { return search }
        let apps = catalog.index()
        if let command = inBrowser(text, apps: apps) { return command }
        guard let request = openRequest(text), !request.isEmpty else { return nil }
        return open(request, wantsWebsite: false, apps: apps)
    }

    // MARK: - Opening

    private static let openVerbs = [
        "打开一下", "打开", "启动", "开启", "运行", "进入", "切换到", "切到", "访问", "去", "上", "open ", "launch "
    ]
    /// Words around the name that say nothing about what to open.
    private static let fillers = [
        "这个软件", "这个应用", "这个app", "这个网站", "应用程序", "软件", "应用", "app", "客户端", "一下", "吧", "呗", "啊", "谢谢",
        "好吗", "可以吗", "行吗", "吗"
    ]
    private static let webWords = ["网页版", "官方网站", "官网", "网站", "网页", "首页", "主页"]
    /// Also the names of buttons and tabs in many apps, so the screen decides what is meant.
    private static let ambiguous: Set<String> = ["设置", "预览", "信息", "提醒", "邮件", "照片", "日历"]
    /// What may follow the name when the user wants something done in the app.
    private static let connectors = [
        "，", ",", "、", "然后", "并", "再", "后", "写", "新建", "创建", "搜", "查", "找", "播放", "输入", "给", "发"
    ]

    /// By file name: "打开谷歌浏览器搜索X" is one step in these, but not in an app that merely has a search field.
    private static let browsers: Set<String> = [
        "Google Chrome", "Safari", "Microsoft Edge", "Firefox", "Arc", "Brave Browser", "Opera", "Vivaldi"
    ]

    /// "打开谷歌浏览器，给我搜索X", "用Chrome打开B站": straight to the page instead of opening the browser first.
    private static func inBrowser(_ text: String, apps: AppCatalog.Index) -> QuickCommand? {
        guard let lead = ["打开", "启动", "切换到", "使用", "用", "在", "去"].first(where: text.hasPrefix) else { return nil }
        let rest = trimEdges(String(text.dropFirst(lead.count)))
        for length in stride(from: min(rest.count - 1, 20), to: 1, by: -1) {
            let name = trimEdges(String(rest.prefix(length)))
            // Nil stands for the default browser.
            var browser: String?
            if !["浏览器", "默认浏览器"].contains(name) {
                guard let app = apps.findQuickly(name).map(AppCatalog.fileName), browsers.contains(app) else { continue }
                browser = app
            }
            var request = trimEdges(String(rest.dropFirst(length)))
            while let word = (["里面", "上面", "里", "中", "上", "然后", "并且", "并", "再"] + politeLeads).first(where: request.hasPrefix) {
                request = trimEdges(String(request.dropFirst(word.count)))
            }
            let command = webSearch(request) ?? openRequest(request).flatMap { open($0, wantsWebsite: true, apps: apps) }
            guard let command, command.finishesTask, command.action.kind == .openURL, let address = command.action.url else { return nil }
            return QuickCommand(action: openURL(address, label: command.action.label, browser: browser), summary: command.summary)
        }
        return nil
    }

    /// The part after the verb of "打开X" or "把X打开".
    private static func openRequest(_ text: String) -> String? {
        for verb in openVerbs where text.lowercased().hasPrefix(verb) {
            return trimEdges(String(text.dropFirst(verb.count)))
        }
        guard text.hasPrefix("把") else { return nil }
        for ending in ["打开一下", "打开", "启动"] where text.hasSuffix(ending) {
            return trimEdges(String(text.dropFirst().dropLast(ending.count)))
        }
        return nil
    }

    private static func open(_ request: String, wantsWebsite: Bool, apps: AppCatalog.Index) -> QuickCommand? {
        if ambiguous.contains(request) { return nil }

        // The complete name first: a filler word can be part of it.
        var name = request
        var names: [String] = []
        var wantsWebsite = wantsWebsite
        while !name.isEmpty {
            names.append(name)
            if let command = openExactly(name, wantsWebsite: wantsWebsite, apps: apps) { return command }
            if name.hasSuffix("）") || name.hasSuffix(")"), let start = name.lastIndex(where: { "（(".contains($0) }) {
                name = trimEdges(String(name[..<start]))
            } else if let word = webWords.first(where: name.hasSuffix) {
                wantsWebsite = true
                name = trimEdges(String(name.dropLast(word.count)))
            } else if let word = fillers.first(where: name.lowercased().hasSuffix) {
                name = trimEdges(String(name.dropLast(word.count)))
            } else {
                break
            }
        }

        if !wantsWebsite, let app = names.lazy.compactMap(apps.findMisheard).first {
            let name = AppCatalog.fileName(app)
            return QuickCommand(action: openApp(name), summary: "已打开\(name)")
        }

        // "打开备忘录写一句话": open the app at once and leave the rest to the model.
        for length in stride(from: request.count - 1, to: 1, by: -1) {
            let rest = request.dropFirst(length)
            guard connectors.contains(where: rest.hasPrefix), !rest.hasPrefix("播放器") else { continue }
            let name = trimEdges(String(request.prefix(length)))
            guard !ambiguous.contains(name) else { continue }
            if apps.find(name) != nil {
                return QuickCommand(action: openApp(name), summary: "已打开\(name)", finishesTask: false)
            }
            if let app = apps.findMisheard(name) {
                let name = AppCatalog.fileName(app)
                return QuickCommand(action: openApp(name), summary: "已打开\(name)", finishesTask: false)
            }
        }
        return nil
    }

    private static func openExactly(_ name: String, wantsWebsite: Bool, apps: AppCatalog.Index) -> QuickCommand? {
        if !wantsWebsite, apps.find(name) != nil {
            return QuickCommand(action: openApp(name), summary: "已打开\(name)")
        }
        if let site = WebsiteCatalog.find(name) {
            let summary = wantsWebsite ? "已打开\(site.name)网页" : "这台 Mac 没装\(site.name)客户端，已打开网页版"
            return QuickCommand(action: openURL(site.address, label: "打开\(site.name)网页版"), summary: summary)
        }
        if let address = webAddress(name) {
            return QuickCommand(action: openURL(address, label: "打开网址"), summary: "已打开 \(name)")
        }
        return nil
    }

    private static let topLevelDomains: Set<String> = ["com", "cn", "net", "org", "io", "dev", "ai", "tv", "edu", "gov"]

    /// Without a scheme only common endings count, so that "readme.md" stays a file name.
    private static func webAddress(_ text: String) -> String? {
        if text.lowercased().hasPrefix("http") { return WebLink.parse(text) == nil ? nil : text }
        let address = "https://" + text
        guard text.allSatisfy({ $0.isASCII && !$0.isWhitespace }),
              let labels = WebLink.parse(address)?.host()?.split(separator: "."), labels.count >= 2,
              let last = labels.last, topLevelDomains.contains(last.lowercased()) else { return nil }
        return address
    }

    private static func openApp(_ name: String) -> PlannedDesktopAction {
        PlannedDesktopAction(kind: .openApp, label: "打开\(name)", reason: "", appName: name)
    }

    private static func openURL(_ address: String, label: String, browser: String? = nil) -> PlannedDesktopAction {
        PlannedDesktopAction(kind: .openURL, label: label, reason: "", appName: browser, url: address)
    }

    // MARK: - Searching

    private static let searchVerbs = ["搜索一下", "搜索", "搜一下", "搜一搜", "搜搜", "搜", "search for "]
    /// Signs of a further step, or of a search that is not meant for the web.
    private static let notJustASearch = [
        "，", ",", "。", "；", ";", "然后", "接着", "之后", "并且", "并把", "再", "打开", "点开", "点击", "播放", "第一个", "下载", "发给", "发送",
        "复制", "保存", "总结", "告诉我", "帮我",
        "这个", "那个", "这段", "选中", "屏幕", "当前", "桌面", "文件", "电脑", "本机", "剪贴板", "聊天记录", "邮件", "窗口", "页面", "应用里"
    ]
    /// "搜索按钮在哪" asks about something on the screen.
    private static let controlWords = ["按钮", "框", "栏", "图标", "功能", "记录", "历史", "结果"]

    private static func webSearch(_ text: String) -> QuickCommand? {
        var site = WebsiteCatalog.defaultSearch
        var words = after(searchVerbs, in: text)

        if words == nil {
            // "在B站搜猫", "打开淘宝搜索键盘", "百度一下天气"
            var rest = Substring(text)
            for lead in ["在", "用", "打开", "去", "上", "到"] where rest.hasPrefix(lead) {
                rest = rest.dropFirst(lead.count)
                break
            }
            for length in stride(from: min(rest.count - 1, 16), to: 1, by: -1) {
                guard let match = WebsiteCatalog.find(trimEdges(String(rest.prefix(length)))) else { continue }
                var tail = trimEdges(String(rest.dropFirst(length)))
                for word in ["里面", "上面", "网站", "里", "上"] where tail.hasPrefix(word) {
                    tail = trimEdges(String(tail.dropFirst(word.count)))
                    break
                }
                let isEngine = ["百度", "谷歌", "必应"].contains(match.name)
                guard let found = after(isEngine ? searchVerbs + ["一下"] : searchVerbs, in: tail) else { continue }
                (site, words) = (match, found)
                break
            }
        }

        guard let words, !words.isEmpty,
              !notJustASearch.contains(where: words.contains),
              !controlWords.contains(where: words.hasPrefix),
              let address = site.searchAddress(for: words) else { return nil }
        return QuickCommand(action: openURL(address, label: "在\(site.name)搜索"), summary: "已在\(site.name)搜索「\(words)」")
    }

    private static func after(_ verbs: [String], in text: String) -> String? {
        verbs.first(where: text.lowercased().hasPrefix).map { trimEdges(String(text.dropFirst($0.count))) }
    }

    // MARK: - Text

    private static let politeLeads = [
        "请", "麻烦", "帮我", "帮忙", "给我", "替我", "你", "我想要", "我想", "我要", "可不可以", "可以", "能不能", "能", "现在", "直接", "元枢"
    ]

    private static func trimLead(_ text: String) -> String {
        var text = text
        while let lead = politeLeads.first(where: text.hasPrefix) {
            text = trimEdges(String(text.dropFirst(lead.count)))
        }
        return text
    }

    private static func trimEdges(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。.!！?？~～，,、：:「」“”\"'《》")))
    }
}
