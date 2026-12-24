import Foundation

/// What still has to be configured before Yuanshu can work. While anything is missing the settings
/// window opens at launch.
public enum SetupItem: Sendable, Hashable {
    case apiKey(ProviderKind)
    case screenRecording
    case accessibility

    public var title: String {
        switch self {
        case .apiKey(let provider): return "填写 \(provider.displayName) 的 API Key"
        case .screenRecording: return "授予「屏幕录制」权限，让元枢看得到屏幕"
        case .accessibility: return "授予「辅助功能」权限，让元枢能操作键盘和鼠标"
        }
    }

    public static func missing(provider: ProviderKind, hasKey: Bool, permissions: MacPermissionStatus) -> [SetupItem] {
        var items: [SetupItem] = []
        if !hasKey { items.append(.apiKey(provider)) }
        if !permissions.screenRecording { items.append(.screenRecording) }
        if !permissions.accessibility { items.append(.accessibility) }
        return items
    }
}
