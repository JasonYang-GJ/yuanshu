import AppKit
import Combine
import Foundation
import YuanshuCore

/// Loudness history for the waveform. Separate from `AppState` because it changes 25 times a
/// second and would otherwise redraw every view.
@MainActor
final class VoiceMeter: ObservableObject {
    static let barCount = 9
    @Published private(set) var levels = [Double](repeating: 0, count: barCount)
    @Published private(set) var isAssistant = false

    func push(_ level: Double, isAssistant: Bool) {
        levels.removeFirst()
        levels.append(level)
        if self.isAssistant != isAssistant { self.isAssistant = isAssistant }
    }

    func reset() {
        levels = [Double](repeating: 0, count: Self.barCount)
    }
}

/// Something written on the desktop.
struct DesktopNote: Equatable {
    let text: String
    var isProblem = false
}

enum ConnectionTestState: Equatable {
    case idle
    case running
    case finished(ConnectionReport)
}

@MainActor
final class AppState: ObservableObject {
    @Published var phase: OrchestratorPhase = .idle
    @Published var inputText: String = "" {
        didSet { if !inputText.isEmpty { warmUpConnection() } }
    }
    @Published var permissionStatus: MacPermissionStatus = MacPermissionStatus(screenRecording: false, accessibility: false)
    @Published var hasMicrophoneAccess = false
    @Published var apiKeyDraft: String = "" {
        didSet { if !apiKeyDraft.isEmpty, apiKeyDraft != oldValue { plannerTest = .idle } }
    }
    @Published var saveNotice: String = ""
    @Published var voiceKeyDraft: String = "" {
        didSet { if !voiceKeyDraft.isEmpty, voiceKeyDraft != oldValue { voiceTest = .idle } }
    }
    @Published var voiceSaveNotice: String = ""
    @Published var keyPendingRemoval: ProviderKind?
    @Published private(set) var plannerTest: ConnectionTestState = .idle
    @Published private(set) var voiceTest: ConnectionTestState = .idle

    /// True while the island shows its text field, which only the menu or its shortcut opens.
    @Published var isInputOpen = false {
        didSet { if isInputOpen { warmUpConnection() } }
    }
    /// True while a highlight is drawn on the screen.
    private var hasAnnotation = false {
        didSet { if hasAnnotation != oldValue { watchForDismissal() } }
    }

    /// nil while no conversation is running.
    @Published private(set) var voicePhase: VoicePhase?
    let meter = VoiceMeter()

    @Published var providerConfig: ProviderConfiguration {
        didSet {
            guard providerConfig != oldValue else { return }
            Self.save(providerConfig, forKey: Self.providerConfigDefaultsKey)
            // A result only speaks for the settings it was made with.
            plannerTest = .idle
        }
    }
    @Published var voiceConfig: VoiceConfiguration {
        didSet {
            guard voiceConfig != oldValue else { return }
            Self.save(voiceConfig, forKey: Self.voiceConfigDefaultsKey)
            voiceTest = .idle
            if voiceConfig.replyStyle != oldValue.replyStyle, let voiceSession {
                // The model has to be told, which takes a new conversation.
                restartsVoice = true
                Task { await voiceSession.stop() }
            }
        }
    }

    let keychain = KeychainStore()
    let permissions = PermissionsManager()
    /// Shared by tasks and voice, so both together still run a single capture stream.
    private let screenCapturer = SharedScreenCapturer()
    let orchestrator: TaskOrchestrator

    var onOverlayUpdated: ((OverlayCue?) -> Void)?
    var onTaskPhase: ((OrchestratorPhase) -> Void)?
    /// Writes on the desktop; nil wipes it.
    var onNote: ((DesktopNote?) -> Void)?
    /// Called right before a task starts, so the keyboard is back in the user's app by then.
    var onTaskWillStart: (() -> Void)?
    @Published var voiceHotKey: String?
    @Published var typingHotKey: String?

    private var voiceSession: VoiceSession?
    private var restartsVoice = false
    private var lastReply = ""
    /// The running task is a plain "open this", whose result speaks for itself.
    private var isQuickTask = false
    private var annotationTimer: Task<Void, Never>?
    private var annotationMonitor: Any?

    private static let providerConfigDefaultsKey = "com.yuanshu.mac.providerConfig.v1"
    private static let voiceConfigDefaultsKey = "com.yuanshu.mac.voiceConfig.v1"

    init() {
        orchestrator = TaskOrchestrator(capturer: screenCapturer)
        providerConfig = Self.load(ProviderConfiguration.self, forKey: Self.providerConfigDefaultsKey)?
            .replacingRetiredModel() ?? ProviderConfiguration(provider: .claude)
        voiceConfig = Self.load(VoiceConfiguration.self, forKey: Self.voiceConfigDefaultsKey) ?? VoiceConfiguration()

        refreshPermissions()

        orchestrator.onPhaseChange = { [weak self] newPhase in
            guard let self else { return }
            setPhase(newPhase)
            onTaskPhase?(newPhase)
            voiceSession?.taskPhaseChanged(newPhase)
        }
        orchestrator.onOverlayChange = { [weak self] cue in
            self?.hasAnnotation = cue?.style == .highlight
            self?.onOverlayUpdated?(cue)
        }
    }

    // MARK: - Derived state

    var isBusy: Bool {
        switch phase {
        case .observing, .executing, .awaitingHighRiskConfirmation:
            return true
        default:
            return false
        }
    }

    var isGuiding: Bool {
        if case .guiding = phase { return true }
        return false
    }

    var isAwaitingConfirmation: Bool {
        if case .awaitingHighRiskConfirmation = phase { return true }
        return false
    }

    var isVoiceActive: Bool { voicePhase != nil }

    /// Everything else fits in the small capsule.
    var showsCard: Bool { isAwaitingConfirmation || isInputOpen }

    var shortcutHint: String? {
        let hints = [voiceHotKey.map { "\($0) 开始或结束说话" }, typingHotKey.map { "\($0) 改用打字" }].compactMap { $0 }
        return hints.isEmpty ? nil : hints.joined(separator: "，") + "。也可以右键点击麦克风打开菜单。"
    }

    func refreshPermissions() {
        permissionStatus = permissions.currentStatus()
        hasMicrophoneAccess = permissions.hasMicrophoneAccess
    }

    // MARK: - Setup

    var missingSetup: [SetupItem] {
        SetupItem.missing(
            provider: providerConfig.provider,
            hasKey: keychain.hasKey(for: providerConfig.provider),
            permissions: permissionStatus
        )
    }

    /// Returns the text to show next to the button.
    func saveKey(_ key: String, for provider: ProviderKind) -> String {
        do {
            try keychain.saveKey(key, for: provider)
            keyChanged(for: provider)
            return "已安全写入 macOS Keychain"
        } catch {
            return error.localizedDescription
        }
    }

    func removeKey(for provider: ProviderKind) {
        let notice: String
        do {
            try keychain.deleteKey(for: provider)
            keyChanged(for: provider)
            notice = "已从 Keychain 清除 Key"
        } catch {
            notice = error.localizedDescription
        }
        if provider == providerConfig.provider { saveNotice = notice }
        if provider == voiceConfig.vendor.provider { voiceSaveNotice = notice }
    }

    private func keyChanged(for provider: ProviderKind) {
        if provider == providerConfig.provider { plannerTest = .idle }
        if provider == voiceConfig.vendor.provider { voiceTest = .idle }
    }

    /// Tests what is typed, or the saved key when the field is empty.
    private func keyToTest(_ draft: String, for provider: ProviderKind) -> String {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        return typed.isEmpty ? keychain.loadKey(for: provider) ?? "" : typed
    }

    func testPlanner() {
        let config = providerConfig
        let key = keyToTest(apiKeyDraft, for: config.provider)
        plannerTest = .running
        Task {
            let report = await ConnectionTester.testPlanner(config: config, apiKey: key)
            if config == providerConfig, plannerTest == .running { plannerTest = .finished(report) }
        }
    }

    func testVoice() {
        let config = voiceConfig
        let key = keyToTest(voiceKeyDraft, for: config.vendor.provider)
        voiceTest = .running
        Task {
            let report = await ConnectionTester.testVoice(configuration: config, apiKey: key)
            if config == voiceConfig, voiceTest == .running { voiceTest = .finished(report) }
        }
    }

    // MARK: - Tasks

    func submitCurrentInput() {
        let goal = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !goal.isEmpty else { return }
        if let problem = startTask(goal: goal) {
            setPhase(.failed(problem))
        } else {
            inputText = ""
        }
    }

    /// Returns why the task could not start, or nil.
    private func startTask(goal: String) -> String? {
        refreshPermissions()
        // Plain requests like "打开哔哩哔哩" are done here and now, without a screenshot or a model.
        let command = QuickCommand.parse(goal)
        if let command, command.finishesTask {
            prepareForTask()
            isQuickTask = true
            orchestrator.start(command)
            return nil
        }
        if !permissionStatus.screenRecording {
            return "请先在设置里授予「屏幕录制」权限"
        }
        guard let apiKey = keychain.loadKey(for: providerConfig.provider), !apiKey.isEmpty else {
            return "尚未配置 \(providerConfig.provider.displayName) 的 API Key"
        }

        prepareForTask()
        let provider = PlannerProviderFactory.make(config: providerConfig, apiKey: apiKey)
        // Without accessibility the task can still answer and point things out.
        orchestrator.start(goal: goal, canAct: permissionStatus.accessibility, headStart: command, provider: provider)
        return nil
    }

    private func prepareForTask() {
        onTaskWillStart?()
        onNote?(nil)
        isQuickTask = false
    }

    /// The user is about to ask for something: have the connection to the model ready by then.
    private func warmUpConnection() {
        PlannerHTTP.warmUp(endpoint: providerConfig.endpoint)
    }

    func stopCurrentTask() {
        voiceSession?.silence()
        guard isBusy else { return }
        orchestrator.cancel(reasonText: "已停止当前任务")
    }

    func dismissGuideOverlay() {
        guard hasAnnotation else { return }
        hasAnnotation = false
        onOverlayUpdated?(nil)
        if isGuiding { setPhase(.idle) }
    }

    /// An annotation goes away by itself: with the next click anywhere, with Esc, or after a while.
    private func watchForDismissal() {
        annotationTimer?.cancel()
        if let annotationMonitor { NSEvent.removeMonitor(annotationMonitor) }
        annotationMonitor = nil
        guard hasAnnotation else { return }
        annotationMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard event.type != .keyDown || event.keyCode == 53 else { return }
            MainActor.assumeIsolated { self?.dismissGuideOverlay() }
        }
        annotationTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            self?.dismissGuideOverlay()
        }
    }

    private func setPhase(_ newPhase: OrchestratorPhase) {
        phase = newPhase
        switch newPhase {
        case .completed(let text):
            // A spoken conversation says it; a plain "open this" is there to see.
            let isSpoken = isVoiceActive && voiceConfig.replyStyle == .voice
            if !isQuickTask, !isSpoken { write(text) }
        case .failed(let text):
            write(text, isProblem: true)
        default:
            break
        }
    }

    private func write(_ text: String, isProblem: Bool = false) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        onNote?(DesktopNote(text: text, isProblem: isProblem))
    }

    // MARK: - Voice

    func toggleVoice() {
        if let voiceSession {
            Task { await voiceSession.stop() }
        } else {
            startVoice()
        }
    }

    private func startVoice() {
        refreshPermissions()
        let vendor = voiceConfig.vendor
        guard let apiKey = keychain.loadKey(for: vendor.provider), !apiKey.isEmpty else {
            write("说话需要 \(vendor.provider.displayName) 的 API Key，请在设置里填写", isProblem: true)
            return
        }

        let canSeeScreen = voiceConfig.sharesScreen && permissionStatus.screenRecording
        if voiceConfig.sharesScreen, !canSeeScreen {
            write("没有「屏幕录制」权限，这次看不到你的屏幕", isProblem: true)
        }
        let session = VoiceSession(
            configuration: voiceConfig,
            apiKey: apiKey,
            screen: canSeeScreen ? screenCapturer.beginSession() : nil,
            appNames: { AppCatalog().spokenNames() }
        ) { [weak self] command in
            self?.run(command) ?? VoiceCommandResult(succeeded: false, message: "元枢正在退出。")
        }
        voiceSession = session
        voicePhase = .connecting
        lastReply = ""
        meter.reset()

        Task { [weak self] in
            for await update in session.updates { self?.apply(update) }
        }
        Task { await session.start() }
    }

    private func apply(_ update: VoiceUpdate) {
        switch update {
        case .phase(let phase):
            voicePhase = phase
            if phase == .hearing { warmUpConnection() }
        case .level(let level, let isAssistant):
            meter.push(level, isAssistant: isAssistant)
        case .caption(let caption):
            // Captions also arrive for what the user says, long after the last answer has faded.
            guard caption.assistant != lastReply else { return }
            lastReply = caption.assistant
            if voiceConfig.replyStyle == .text { write(caption.assistant) }
        case .notice(let text):
            write(text, isProblem: true)
        case .ended(let message):
            voiceSession = nil
            voicePhase = nil
            hasMicrophoneAccess = permissions.hasMicrophoneAccess
            if let message { write(message, isProblem: true) }
            if restartsVoice {
                restartsVoice = false
                if message == nil { startVoice() }
            }
        }
    }

    private func run(_ command: VoiceCommand) -> VoiceCommandResult {
        switch command {
        case .startTask(let goal):
            if let problem = startTask(goal: goal) {
                return VoiceCommandResult(succeeded: false, message: "没有启动：\(problem)")
            }
            return VoiceCommandResult(succeeded: true, message: "已启动，结果稍后送达。")
        case .stopTask:
            if isBusy {
                orchestrator.cancel(reasonText: "已停止当前任务")
                return VoiceCommandResult(succeeded: true, message: "已停止。")
            }
            if isGuiding { dismissGuideOverlay() }
            return VoiceCommandResult(succeeded: true, message: "当前没有正在进行的任务。")
        }
    }

    // MARK: - Persistence

    private static func load<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }

    private static func save(_ value: some Encodable, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}
