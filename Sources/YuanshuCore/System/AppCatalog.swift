import CoreServices
import Foundation

/// Finds installed apps by the name a person would use, in Chinese or English and whatever
/// language macOS runs in.
public struct AppCatalog: Sendable {
    public static let standardDirectories = [
        "/Applications",
        "/System/Applications",
        "\(NSHomeDirectory())/Applications",
        // Finder and Safari live outside the usual folders.
        "/System/Library/CoreServices/Finder.app",
        "/System/Cryptexes/App/System/Applications"
    ].map { URL(fileURLWithPath: $0) }

    /// Common names → file names, best candidate first.
    private static let aliases: [String: [String]] = {
        let table: [([String], [String])] = [
            (["微信"], ["WeChat"]),
            (["企业微信"], ["WeCom", "企业微信"]),
            (["钉钉"], ["DingTalk"]),
            (["b站", "哔哩哔哩", "bilibili", "哔站", "小破站"], ["哔哩哔哩", "bilibili"]),
            (["抖音"], ["Douyin"]),
            (["飞书"], ["Lark", "Feishu"]),
            (["备忘录", "便笺"], ["Notes"]),
            (["访达", "文件管理器"], ["Finder"]),
            (["系统设置", "系统偏好设置", "设置", "system preferences"], ["System Settings", "System Preferences"]),
            (["日历"], ["Calendar"]),
            (["终端", "命令行"], ["Terminal"]),
            (["计算器"], ["Calculator"]),
            (["网易云音乐", "网易云"], ["NeteaseMusic"]),
            (["qq音乐"], ["QQMusic"]),
            (["谷歌浏览器", "chrome", "谷歌chrome"], ["Google Chrome"]),
            (["浏览器"], ["Google Chrome", "Safari"]),
            (["safari浏览器"], ["Safari"]),
            (["edge", "edge浏览器"], ["Microsoft Edge"]),
            (["邮件", "邮箱"], ["Mail"]),
            (["信息", "短信"], ["Messages"]),
            (["通讯录"], ["Contacts"]),
            (["提醒事项", "提醒"], ["Reminders"]),
            (["照片", "相册"], ["Photos"]),
            (["地图"], ["Maps"]),
            (["音乐"], ["Music"]),
            (["预览"], ["Preview"]),
            (["文本编辑"], ["TextEdit"]),
            (["活动监视器"], ["Activity Monitor"]),
            (["磁盘工具"], ["Disk Utility"]),
            (["快捷指令"], ["Shortcuts"]),
            (["天气"], ["Weather"]),
            (["app store", "应用商店"], ["App Store"]),
            (["word", "微软word", "word文档"], ["Microsoft Word"]),
            (["excel", "微软excel", "excel表格"], ["Microsoft Excel"]),
            (["ppt", "powerpoint", "微软ppt"], ["Microsoft PowerPoint"]),
            (["克劳德"], ["Claude"]),
            (["vscode", "vs code"], ["Visual Studio Code"]),
            (["反重力"], ["Antigravity"]),
            (["电报"], ["Telegram"])
        ]
        var result: [String: [String]] = [:]
        for (names, targets) in table {
            for name in names { result[normalize(name)] = targets }
        }
        return result
    }()

    private let directories: [URL]

    public init(directories: [URL] = AppCatalog.standardDirectories) {
        self.directories = directories
    }

    public func find(_ name: String) -> URL? {
        index().find(name)
    }

    /// The one installed app whose name sounds like this, for names that were misheard.
    public func findMisheard(_ name: String) -> URL? {
        index().findMisheard(name)
    }

    /// What the user's own apps are called, for a model that has to recognize spoken names.
    public func spokenNames(limit: Int = 120) -> [String] {
        func isChinese(_ text: String) -> Bool { text.unicodeScalars.contains { (0x4E00...0x9FFF).contains($0.value) } }
        // Models know the names of the apps that come with macOS.
        return installedApps().filter { !$0.path.hasPrefix("/System/") }.prefix(limit).map { app in
            let name = Self.fileName(app)
            let nicknames = Self.aliases.filter { $0.value.contains(name) }.keys.sorted()
            var others: [String] = []
            for other in Self.displayNames(of: app) + nicknames where isChinese(other) && other != name && !others.contains(other) {
                others.append(other)
            }
            let text = others.isEmpty ? name : "\(name)（\(others.prefix(3).joined(separator: "、"))）"
            return String(text.filter { !$0.isNewline }.prefix(60))
        }
    }

    public func index() -> Index {
        Index(apps: installedApps())
    }

    /// The installed apps at one moment, for several lookups in a row.
    public final class Index {
        private let apps: [URL]
        private let byFileName: [String: URL]
        // Display names mean reading every bundle, so only do it when a file name does not match.
        private lazy var byDisplayName = Dictionary(
            apps.flatMap { app in AppCatalog.displayNames(of: app).map { (AppCatalog.normalize($0), app) } },
            uniquingKeysWith: { first, _ in first }
        )

        init(apps: [URL]) {
            self.apps = apps
            byFileName = Dictionary(
                apps.map { (AppCatalog.normalize(AppCatalog.fileName($0)), $0) }, uniquingKeysWith: { first, _ in first }
            )
        }

        /// Only file names and common names, which needs no look into the apps.
        func findQuickly(_ name: String) -> URL? {
            let requested = AppCatalog.normalize(name)
            return ([requested] + (AppCatalog.aliases[requested] ?? []).map(AppCatalog.normalize)).lazy
                .compactMap { self.byFileName[$0] }.first
        }

        public func find(_ name: String) -> URL? {
            if let app = findQuickly(name) { return app }
            let requested = AppCatalog.normalize(name)
            guard !requested.isEmpty else { return nil }
            let wanted = [requested] + (AppCatalog.aliases[requested] ?? []).map(AppCatalog.normalize)
            return wanted.lazy.compactMap { self.byDisplayName[$0] }.first
        }

        /// Nil when several apps would fit.
        public func findMisheard(_ name: String) -> URL? {
            let heard = AppCatalog.normalize(name)
            var matches = Set<URL>()
            for (known, app) in byFileName where SoundsLike.matches(heard, known) { matches.insert(app) }
            // "work buddy" for "WorkBuddy AI": complete words only, "Chro" is not a name.
            for app in apps where AppCatalog.beginsWithWords(heard, AppCatalog.fileName(app)) { matches.insert(app) }
            for (known, app) in byDisplayName where SoundsLike.matches(heard, known) { matches.insert(app) }
            for alias in AppCatalog.aliases.keys where SoundsLike.matches(heard, alias) {
                if let app = find(alias) { matches.insert(app) }
            }
            return matches.count == 1 ? matches.first : nil
        }
    }

    /// Installed apps with a similar name, so a model that guessed wrong can correct itself.
    public func suggestions(for name: String, limit: Int = 5) -> [String] {
        let requested = Self.normalize(name)
        guard requested.count >= 2 else { return [] }
        return Array(installedApps().lazy.filter { app in
            ([Self.fileName(app)] + Self.displayNames(of: app)).contains {
                let candidate = Self.normalize($0)
                return candidate.contains(requested) || (candidate.count >= 2 && requested.contains(candidate))
            }
        }.map(Self.fileName).prefix(limit))
    }

    /// Apps in each directory and one folder below it (Utilities, vendor folders).
    private func installedApps() -> [URL] {
        func children(of url: URL) -> [URL] {
            (try? FileManager.default.contentsOfDirectory(
                at: url, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles
            ))?.sorted { $0.path < $1.path } ?? []
        }
        return directories.flatMap { directory -> [URL] in
            if directory.pathExtension == "app" {
                return FileManager.default.fileExists(atPath: directory.path) ? [directory] : []
            }
            return children(of: directory).flatMap { item in
                item.pathExtension == "app" ? [item] : children(of: item).filter { $0.pathExtension == "app" }
            }
        }
    }

    static func fileName(_ app: URL) -> String {
        app.deletingPathExtension().lastPathComponent
    }

    /// Names shown by Finder and Spotlight, plus the app's own Chinese names, which macOS does not
    /// report while it runs in another language.
    private static func displayNames(of app: URL) -> [String] {
        var names = [FileManager.default.displayName(atPath: app.path)]
        if let item = MDItemCreateWithURL(nil, app as CFURL),
           let name = MDItemCopyAttribute(item, kMDItemDisplayName) as? String {
            names.append(name)
        }

        let contents = app.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        var tables = [dictionary(at: contents.appendingPathComponent("Info.plist"))]
        // System apps keep all languages in one file.
        let combined = dictionary(at: resources.appendingPathComponent("InfoPlist.loctable"))
        for language in ["zh-Hans", "zh_CN", "zh-Hant", "zh_TW", "zh_HK"] {
            tables.append(combined?[language] as? [String: Any])
            tables.append(dictionary(at: resources.appendingPathComponent("\(language).lproj/InfoPlist.strings")))
        }
        for table in tables {
            names += ["CFBundleDisplayName", "CFBundleName"].compactMap { table?[$0] as? String }
        }
        return names
    }

    private static func dictionary(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// True when `heard` is the first word or words of a longer Latin name.
    private static func beginsWithWords(_ heard: String, _ name: String) -> Bool {
        guard heard.count >= 4, heard.allSatisfy(\.isASCII) else { return false }
        var start = ""
        for word in name.split(separator: " ").dropLast() {
            start += normalize(String(word))
            if start == heard { return true }
        }
        return false
    }

    /// Leaves only what is heard: "Anti-Gravity", "anti gravity" and "Antigravity" are the same name.
    /// A slash stays, because a path is not a name.
    static func normalize(_ name: String) -> String {
        var text = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
        if text.hasSuffix(".app") { text.removeLast(4) }
        return text.filter { $0.isLetter || $0.isNumber || "+#/".contains($0) }
    }
}
