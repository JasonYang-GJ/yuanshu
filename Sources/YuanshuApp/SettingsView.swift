import SwiftUI
import YuanshuCore

struct SettingsView: View {
    static let size = CGSize(width: 500, height: 680)

    @ObservedObject var state: AppState
    @ObservedObject var launchAtLogin: LaunchAtLogin

    var body: some View {
        Form {
            if !state.missingSetup.isEmpty { setupGuide }
            plannerSection
            voiceSection
            permissionSection
            startupSection
        }
        .formStyle(.grouped)
        .frame(width: Self.size.width, height: Self.size.height)
        .onAppear {
            state.refreshPermissions()
            launchAtLogin.refresh()
        }
        .alert(
            "清除 \(state.keyPendingRemoval?.displayName ?? "") 的 API Key？",
            isPresented: Binding(
                get: { state.keyPendingRemoval != nil },
                set: { if !$0 { state.keyPendingRemoval = nil } }
            ),
            presenting: state.keyPendingRemoval
        ) { provider in
            Button("清除", role: .destructive) { state.removeKey(for: provider) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("Key 会从 macOS Keychain 删除，无法恢复。主模型和实时语音如果用的是同一家服务商，会一起失效。")
        }
    }

    // MARK: Sections

    private var setupGuide: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("还差 \(state.missingSetup.count) 步就能使用元枢", systemImage: "sparkles")
                    .font(.headline)
                ForEach(state.missingSetup, id: \.self) { item in
                    Label(item.title, systemImage: "circle")
                        .foregroundStyle(.secondary)
                }
                if state.missingSetup.contains(where: { $0 == .screenRecording || $0 == .accessibility }) {
                    Text("授权后如果状态没有变化，请退出并重新打开元枢。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var plannerSection: some View {
        Section("模型路由（macOS Keychain 加密存 Key）") {
            Picker("服务商", selection: $state.providerConfig.provider) {
                ForEach(ProviderKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .onChange(of: state.providerConfig.provider) { _, provider in
                state.providerConfig.model = provider.defaultModel
                state.providerConfig.endpoint = provider.defaultEndpoint
                state.apiKeyDraft = ""
                state.saveNotice = ""
            }

            TextField("模型名称", text: $state.providerConfig.model)
            let suggestions = state.providerConfig.provider.suggestedModels
            if !suggestions.isEmpty {
                Picker("常用模型", selection: $state.providerConfig.model) {
                    ForEach(suggestions, id: \.id) { model in
                        Text("\(model.id) · \(model.note)").tag(model.id)
                    }
                    if !suggestions.contains(where: { $0.id == state.providerConfig.model }) {
                        Text("自定义").tag(state.providerConfig.model)
                    }
                }
            }
            TextField("API Endpoint", text: $state.providerConfig.endpoint)

            keyRow(provider: state.providerConfig.provider, draft: $state.apiKeyDraft) {
                state.saveNotice = state.saveKey(state.apiKeyDraft, for: state.providerConfig.provider)
                state.apiKeyDraft = ""
            }
            testRow(state.plannerTest, notice: state.saveNotice, action: state.testPlanner)
        }
    }

    private var voiceSection: some View {
        Section("说话与回复") {
            Picker("元枢的回复", selection: $state.voiceConfig.replyStyle) {
                ForEach(ReplyStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            if let shortcuts = state.shortcutHint {
                Text(shortcuts).font(.caption).foregroundStyle(.secondary)
            }
            Picker("语音服务", selection: $state.voiceConfig.vendor) {
                ForEach(RealtimeVendor.allCases) { vendor in
                    Text(vendor.displayName).tag(vendor)
                }
            }
            .onChange(of: state.voiceConfig.vendor) { _, vendor in
                state.voiceConfig.model = vendor.defaultModel
                // An address for one vendor never works for the other.
                state.voiceConfig.endpoint = ""
                state.voiceKeyDraft = ""
                state.voiceSaveNotice = ""
            }

            TextField("语音模型", text: $state.voiceConfig.model)
            TextField(
                "WebSocket 地址（可选）",
                text: $state.voiceConfig.endpoint,
                prompt: Text("留空使用官方地址，代理填 wss://…")
            )
            Toggle("说话时发送当前屏幕截图", isOn: $state.voiceConfig.sharesScreen)

            keyRow(provider: state.voiceConfig.vendor.provider, draft: $state.voiceKeyDraft) {
                state.voiceSaveNotice = state.saveKey(state.voiceKeyDraft, for: state.voiceConfig.vendor.provider)
                state.voiceKeyDraft = ""
            }
            testRow(state.voiceTest, notice: state.voiceSaveNotice, action: state.testVoice)

            Text("Key 与上方同一服务商的主模型共用。修改后在下一次对话生效。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var permissionSection: some View {
        Section("macOS 系统权限") {
            permissionRow("屏幕录制", isGranted: state.permissionStatus.screenRecording) {
                state.permissions.requestScreenRecordingAccess()
                state.permissions.openScreenRecordingSettings()
            }
            permissionRow("辅助功能（键鼠控制）", isGranted: state.permissionStatus.accessibility) {
                state.permissions.requestAccessibilityAccess()
                state.permissions.openAccessibilitySettings()
            }
            permissionRow("麦克风（语音对话）", isGranted: state.hasMicrophoneAccess) {
                Task {
                    await state.permissions.requestMicrophoneAccess()
                    state.refreshPermissions()
                }
            }
            Button("刷新权限状态", action: state.refreshPermissions)
        }
    }

    private var startupSection: some View {
        Section("启动") {
            Toggle("登录时自动启动", isOn: Binding(get: { launchAtLogin.isOn }, set: launchAtLogin.set))
                .disabled(!launchAtLogin.isInstalled && !launchAtLogin.isOn)
            if !launchAtLogin.note.isEmpty {
                Text(launchAtLogin.note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Rows

    private func keyRow(provider: ProviderKind, draft: Binding<String>, save: @escaping () -> Void) -> some View {
        let isSaved = state.keychain.hasKey(for: provider)
        return HStack {
            SecureField(
                "API Key",
                text: draft,
                prompt: Text(isSaved ? "已配置，输入新 Key 可覆盖" : "输入 \(provider.displayName) API Key")
            )
            Button("保存 Key", action: save)
                .disabled(draft.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("清除 Key", role: .destructive) { state.keyPendingRemoval = provider }
                .disabled(!isSaved)
        }
    }

    private func testRow(_ test: ConnectionTestState, notice: String, action: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Group {
                switch test {
                case .idle:
                    Text(notice).foregroundStyle(.secondary)
                case .running:
                    Text("正在连接…").foregroundStyle(.secondary)
                case .finished(let report):
                    Label(report.message, systemImage: report.succeeded ? "checkmark.circle.fill" : "xmark.octagon.fill")
                        .foregroundStyle(report.succeeded ? .green : .red)
                        .textSelection(.enabled)
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("测试连接", action: action)
                .disabled(test == .running)
        }
    }

    private func permissionRow(_ name: String, isGranted: Bool, request: @escaping () -> Void) -> some View {
        HStack {
            Label(
                "\(name)：\(isGranted ? "已授权" : "未授权")",
                systemImage: isGranted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
            )
            .foregroundStyle(isGranted ? .green : .orange)
            Spacer()
            if !isGranted { Button("去授权", action: request) }
        }
    }
}
