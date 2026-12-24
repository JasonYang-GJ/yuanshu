import Foundation
import ServiceManagement

/// The "open at login" switch. macOS owns the setting, so it is read back rather than stored.
@MainActor
final class LaunchAtLogin: ObservableObject {
    @Published private(set) var isOn = false
    @Published private(set) var note = ""

    /// Registering the copy in `build/` would break at the next build, so only installed apps qualify.
    let isInstalled = ["/Applications", "\(NSHomeDirectory())/Applications"]
        .contains(Bundle.main.bundleURL.deletingLastPathComponent().path)

    init() { refresh() }

    func refresh() {
        let status = SMAppService.mainApp.status
        isOn = status == .enabled || status == .requiresApproval
        if !isInstalled {
            note = "先用 ./scripts/install-mac.sh 安装到「应用程序」，再从那里打开元枢。"
        } else if status == .requiresApproval {
            note = "还需要在「系统设置 → 通用 → 登录项」里允许元枢。"
        } else {
            note = ""
        }
    }

    func set(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refresh()
            if enabled, SMAppService.mainApp.status == .requiresApproval {
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            refresh()
            note = "设置失败：\(error.localizedDescription)"
        }
    }
}
