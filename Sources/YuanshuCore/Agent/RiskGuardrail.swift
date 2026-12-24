import Foundation

public enum RiskCategory: String, Sendable, Equatable, CaseIterable {
    case send, payment, delete, credential, security, destructiveCommand, quit

    fileprivate var keywords: [String] {
        switch self {
        case .send:
            return ["发送", "send", "publish"]
        case .payment:
            return ["提交订单", "付款", "支付", "购买", "转账", "确认支付", "pay", "checkout", "purchase", "transfer"]
        case .delete:
            return ["删除", "永久删除", "清空", "delete", "remove permanently", "empty trash"]
        case .credential:
            return ["密码", "口令", "验证码", "password", "passcode", "2fa", "otp"]
        case .security:
            return ["注销", "权限", "安全设置", "security setting"]
        case .destructiveCommand:
            return ["sudo", "rm -rf"]
        case .quit:
            return []
        }
    }
}

/// Facts observed on this Mac (not claimed by the model) about where an action will land.
public struct RiskContext: Sendable, Equatable {
    /// Accessibility name of the control under the pointer.
    public let targetLabel: String?
    /// Accessibility name of the control under a drag's drop point.
    public let dropLabel: String?
    public let frontmostBundleID: String?
    public let focusIsSecureField: Bool
    /// The user's request involves the clipboard, or this task has put something on it.
    public let taskUsesClipboard: Bool

    public init(
        targetLabel: String? = nil,
        dropLabel: String? = nil,
        frontmostBundleID: String? = nil,
        focusIsSecureField: Bool = false,
        taskUsesClipboard: Bool = false
    ) {
        self.taskUsesClipboard = taskUsesClipboard
        self.targetLabel = targetLabel
        self.dropLabel = dropLabel
        self.frontmostBundleID = frontmostBundleID
        self.focusIsSecureField = focusIsSecureField
    }
}

public struct RiskEvaluation: Sendable, Equatable {
    public let level: ActionRiskLevel
    public let reason: String?
    /// Every kind of danger found locally. Empty when only the model flagged the action.
    public let categories: Set<RiskCategory>

    public init(level: ActionRiskLevel, reason: String? = nil, categories: Set<RiskCategory> = []) {
        self.level = level
        self.reason = reason
        self.categories = categories
    }
}

/// Deterministic local guardrail that decides whether an action can auto-run
/// or must pause for visible human confirmation.
/// Model self-reports can elevate risk to `.high`, never downgrade a locally detected high-risk action.
public struct RiskGuardrail: Sendable {
    /// Any shortcut containing one of these key sets is high risk.
    private static let dangerousShortcuts: [(keys: Set<String>, category: RiskCategory)] = [
        (["cmd", "backspace"], .delete),
        (["cmd", "q"], .quit)
    ]

    /// Apps where pressing Return in the composer sends the message.
    private static let returnSendsBundleIDs: Set<String> = [
        "com.tencent.xinwechat", "com.tencent.qq", "com.tencent.weworkmac",
        "com.alibaba.dingtalkmac", "com.electron.lark", "com.bytedance.macos.feishu",
        "com.apple.mobilesms", "com.tinyspeck.slackmacgap", "com.microsoft.teams2",
        "ru.keepcoder.telegram", "org.telegram.desktop", "net.whatsapp.whatsapp", "com.hnc.discord"
    ]

    public init() {}

    public func evaluate(
        _ action: PlannedDesktopAction,
        context: RiskContext = RiskContext()
    ) -> RiskEvaluation {
        if action.kind == .openURL, WebLink.parse(action.url ?? "") == nil {
            return RiskEvaluation(level: .blocked, reason: "只允许打开完整的 http:// 或 https:// 网址，已拒绝：\((action.url ?? "").prefix(120))")
        }
        if action.kind == .clipboardRead, !context.taskUsesClipboard {
            return RiskEvaluation(level: .high, reason: "任务没有提到剪贴板。其中的内容会发送给模型，需确认后读取")
        }
        if action.kind == .confirmHighRisk {
            return RiskEvaluation(level: .high, reason: action.reason)
        }
        if !action.kind.isActing {
            return RiskEvaluation(level: .low)
        }

        // Local rules run first so the confirmation names the concrete danger.
        if let local = localRisk(of: action, context: context) {
            return local
        }
        if action.modelMarkedHighRisk == true {
            return RiskEvaluation(level: .high, reason: "模型标记该步骤存在高风险，需确认后继续")
        }
        return RiskEvaluation(level: .low)
    }

    /// Categories a piece of text falls into; used to scope what a user's approval covers.
    public func categories(in text: String) -> Set<RiskCategory> {
        let lowered = text.lowercased()
        return Set(RiskCategory.allCases.filter { category in
            category.keywords.contains { lowered.contains($0) }
        })
    }

    private func localRisk(of action: PlannedDesktopAction, context: RiskContext) -> RiskEvaluation? {
        // The host is left out: opening paypal.com is not a payment, but /checkout may be one.
        let link = action.url.flatMap(WebLink.parse)
        let linkText = [link?.path(percentEncoded: false), link?.query(percentEncoded: false)].compactMap { $0 }
        let modelText = ([action.label, action.reason, action.text ?? "", action.appName ?? ""] + linkText).joined(separator: " ")
        let observedText = action.kind.pressesPointer
            ? [context.targetLabel, context.dropLabel].compactMap { $0 }.joined(separator: " ")
            : ""
        let combined = (modelText + " " + observedText).lowercased()
        var reasons: [String] = []
        var found: Set<RiskCategory> = []

        for category in RiskCategory.allCases {
            if let keyword = category.keywords.first(where: { combined.contains($0) }) {
                reasons.append("命中高风险保护规则（\(keyword)），请确认是否执行")
                found.insert(category)
            }
        }

        if let drop = context.dropLabel?.lowercased(), action.kind == .drag || action.kind == .mouseUp,
           drop.contains("废纸篓") || drop.contains("trash") || drop == "bin" {
            reasons.append("将把项目拖入废纸篓，需确认后执行")
            found.insert(.delete)
        }

        let pastes = action.kind == .key && Set(KeyCombo.canonicalTokens(action.keys ?? [])).isSuperset(of: ["cmd", "v"])
        if context.focusIsSecureField, action.kind == .type || pastes {
            reasons.append("正在向密码框输入内容，需确认后执行")
            found.insert(.credential)
        }

        if action.kind == .key || action.kind == .holdKey {
            let pressed = Set(KeyCombo.canonicalTokens(action.keys ?? []))
            for shortcut in Self.dangerousShortcuts where shortcut.keys.isSubset(of: pressed) {
                reasons.append("涉及退出或删除快捷键，需确认后执行")
                found.insert(shortcut.category)
            }
        }

        if submitsMessage(action, bundleID: context.frontmostBundleID) {
            reasons.append("在聊天应用中按回车会发送消息，需确认后执行")
            found.insert(.send)
        }

        guard let reason = reasons.first else { return nil }
        return RiskEvaluation(level: .high, reason: reason, categories: found)
    }

    private func submitsMessage(_ action: PlannedDesktopAction, bundleID: String?) -> Bool {
        guard let bundleID else { return false }
        let pressed = Set(KeyCombo.canonicalTokens(action.keys ?? []))
        let pressesReturn = action.kind == .key && pressed.contains("enter") && !pressed.contains("shift")
        if bundleID.lowercased() == "com.apple.mail" {
            return action.kind == .key && pressed == ["cmd", "shift", "d"]
        }
        guard Self.returnSendsBundleIDs.contains(bundleID.lowercased()) else { return false }
        return pressesReturn || (action.kind == .type && (action.text ?? "").contains(where: \.isNewline))
    }
}
