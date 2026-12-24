import AppKit
import SwiftUI
import YuanshuCore

@MainActor
final class YuanshuAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let state = AppState()
    private var islandController: IslandPanelController?
    private var overlayController = OverlayWindowController()
    private let noteController = DesktopNoteController()
    private var settingsWindow: NSWindow?
    private let launchAtLogin = LaunchAtLogin()
    private var statusItem: NSStatusItem?
    private var hotKeys: [GlobalHotKey] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        state.onOverlayUpdated = { [weak self] cue in
            self?.overlayController.update(cue: cue)
        }
        state.onNote = { [weak self] note in self?.noteController.show(note) }
        state.onTaskPhase = { [weak self] phase in
            self?.overlayController.update(phase: phase)
            // The buttons must be visible, even if the microphone was hidden.
            if case .awaitingHighRiskConfirmation = phase { self?.islandController?.show() }
        }
        state.orchestrator.onCursorMove = { [weak self] point in self?.overlayController.moveCursor(to: point) }
        state.orchestrator.onPointerPress = { [weak self] in self?.overlayController.showPress() }

        let island = IslandPanelController(state: state) { [weak self] in self?.statusItem?.menu }
        self.islandController = island
        island.show()

        state.onTaskWillStart = { [weak island] in island?.releaseFocus() }
        state.orchestrator.onSyntheticInputActive = { [weak island] active in island?.setClickThrough(active) }

        let voiceKey = GlobalHotKey(id: 1, candidates: [.optionSpace, .commandShiftSpace]) { [weak self] in self?.toggleVoice() }
        let typingKey = GlobalHotKey(id: 2, candidates: [.optionShiftSpace]) { [weak island] in island?.toggleFocus() }
        state.voiceHotKey = voiceKey?.shortcut.displayName
        state.typingHotKey = typingKey?.shortcut.displayName
        hotKeys = [voiceKey, typingKey].compactMap { $0 }

        setupMenuBar()

        // The first lookup reads every installed app's name from disk; later ones find it cached.
        Task.detached(priority: .utility) { _ = AppCatalog().find("元枢") }

        // Quiet once everything is set up.
        if !state.missingSetup.isEmpty { openSettings() }
    }

    /// Coming back from System Settings: show the new permission state right away.
    func applicationDidBecomeActive(_ notification: Notification) {
        state.refreshPermissions()
        launchAtLogin.refresh()
    }

    /// Opening the app again from Finder or Launchpad has no window to bring forward, so offer one.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSettings()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        for hotKey in hotKeys { hotKey.unregister() }
    }

    private func setupMenuBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "元枢"

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        self.statusItem = item
    }

    /// Rebuilt on every opening, so titles and check marks are always current.
    func menuNeedsUpdate(_ menu: NSMenu) {
        func add(_ title: String, _ action: Selector, key: String = "", to target: NSMenu? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            (target ?? menu).addItem(item)
            return item
        }
        func title(_ text: String, _ shortcut: String?) -> String { shortcut.map { "\(text)（\($0)）" } ?? text }

        menu.removeAllItems()
        _ = add(title(state.isVoiceActive ? "结束说话" : "开始说话", state.voiceHotKey), #selector(toggleVoice))
        _ = add(title("打字输入", state.typingHotKey), #selector(typeInstead))
        if state.isBusy { _ = add("停止当前任务", #selector(stopTask), key: ".") }
        menu.addItem(.separator())

        let replies = NSMenuItem(title: "元枢的回复", action: nil, keyEquivalent: "")
        let choices = NSMenu()
        for style in ReplyStyle.allCases {
            let item = add(style.displayName, #selector(chooseReplyStyle), to: choices)
            item.representedObject = style.rawValue
            item.state = state.voiceConfig.replyStyle == style ? .on : .off
        }
        replies.submenu = choices
        menu.addItem(replies)
        menu.addItem(.separator())

        _ = add(islandController?.panel.isVisible == true ? "隐藏麦克风" : "显示麦克风", #selector(toggleIsland), key: "i")
        _ = add("设置与权限…", #selector(openSettings), key: ",")
        _ = add("退出元枢", #selector(quitApp), key: "q")
    }

    @objc private func chooseReplyStyle(_ sender: NSMenuItem) {
        guard let style = (sender.representedObject as? String).flatMap(ReplyStyle.init) else { return }
        state.voiceConfig.replyStyle = style
    }

    @objc private func typeInstead() {
        islandController?.focusInput()
    }

    @objc private func toggleIsland() {
        islandController?.toggleVisibility()
    }

    @objc private func openSettings() {
        if settingsWindow == nil {
            let win = NSWindow(
                contentRect: CGRect(origin: .zero, size: SettingsView.size),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            win.title = "元枢 macOS 设置"
            win.center()
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: SettingsView(state: state, launchAtLogin: launchAtLogin))
            self.settingsWindow = win
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc private func toggleVoice() {
        islandController?.show()
        state.toggleVoice()
    }

    @objc private func stopTask() {
        state.stopCurrentTask()
    }

    @objc private func quitApp() {
        state.stopCurrentTask()
        NSApp.terminate(nil)
    }
}

@main
enum YuanshuMacLauncher {
    static func main() {
        let app = NSApplication.shared
        let delegate = YuanshuAppDelegate()
        app.delegate = delegate
        app.run()
    }
}
