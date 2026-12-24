import SwiftUI
import YuanshuCore

/// A small capsule with a microphone. It only grows for the two things that need more room: a
/// confirmation, and typing when that was asked for.
@MainActor
enum IslandLayout {
    static let capsuleHeight: CGFloat = 28
    static let micWidth: CGFloat = 40
    static let waveWidth: CGFloat = 46
    static let stopWidth: CGFloat = 36
    static let inputSize = CGSize(width: 300, height: 38)
    static let confirmSize = CGSize(width: 320, height: 98)

    static func size(for state: AppState) -> CGSize {
        if state.isAwaitingConfirmation { return confirmSize }
        if state.isInputOpen { return inputSize }
        let width = micWidth + (state.isVoiceActive ? waveWidth : 0) + (state.isBusy ? stopWidth : 0)
        return CGSize(width: width, height: capsuleHeight)
    }
}

struct IslandView: View {
    @ObservedObject var state: AppState

    var body: some View {
        ZStack {
            if case .awaitingHighRiskConfirmation(let action, let reason) = state.phase {
                confirmation(action, reason).transition(.opacity)
            } else if state.isInputOpen {
                input.transition(.opacity)
            } else {
                capsule.transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.07, green: 0.08, blue: 0.11).opacity(0.94))
        .clipShape(shape)
        .overlay(shape.strokeBorder(borderColor, lineWidth: 1))
        .animation(.easeOut(duration: 0.22), value: IslandLayout.size(for: state))
        .ignoresSafeArea()
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: state.showsCard ? 16 : IslandLayout.capsuleHeight / 2, style: .continuous)
    }

    // MARK: Capsule

    private var capsule: some View {
        HStack(spacing: 0) {
            if state.isVoiceActive {
                VoiceWaveform(meter: state.meter, phase: state.voicePhase ?? .listening)
                    .frame(width: IslandLayout.waveWidth, height: 18)
                    .padding(.leading, 6)
                    .frame(width: IslandLayout.waveWidth)
            }
            // `IslandPanel` handles mouse clicks on this part, because it can also be dragged.
            Button(action: state.toggleVoice) {
                TimelineView(.animation(minimumInterval: 1 / 30, paused: !isWorking || Pulse.isReduced)) { context in
                    Image(systemName: "mic.fill")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(micColor)
                        .opacity(isWorking ? 0.4 + 0.6 * Pulse.value(at: context.date, period: 1.1) : 1)
                }
                .frame(width: IslandLayout.micWidth, height: IslandLayout.capsuleHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(state.isVoiceActive ? "结束说话" : "开始说话")
            if state.isBusy {
                Button(action: state.stopCurrentTask) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.red)
                        .frame(width: IslandLayout.stopWidth, height: IslandLayout.capsuleHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("停止当前任务")
            }
        }
    }

    private var isWorking: Bool {
        state.isBusy || state.voicePhase == .connecting || state.voicePhase == .thinking
    }

    private var micColor: Color {
        state.isVoiceActive || state.isBusy ? .mint : .white.opacity(0.88)
    }

    // MARK: Cards

    private func confirmation(_ action: String, _ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(action)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
            HStack(alignment: .bottom, spacing: 8) {
                Text(reason)
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                    .lineLimit(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Button("拒绝") {
                    state.orchestrator.resolveHighRiskConfirmation(approved: false)
                }
                .buttonStyle(IslandButtonStyle())
                Button("确认") {
                    state.orchestrator.resolveHighRiskConfirmation(approved: true)
                }
                .buttonStyle(IslandButtonStyle(fill: .orange, text: .black))
            }
        }
        .padding(12)
    }

    private var input: some View {
        TextField("", text: $state.inputText)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .onSubmit(state.submitCurrentInput)
            .accessibilityLabel("输入问题或任务")
    }

    private var borderColor: Color {
        state.isAwaitingConfirmation ? .orange.opacity(0.8) : .white.opacity(0.16)
    }
}

/// The system's prominent style loses its color whenever the window is not key, which for the
/// island is most of the time.
private struct IslandButtonStyle: ButtonStyle {
    var fill: Color = .white.opacity(0.18)
    var text: Color = .white

    func makeBody(configuration: Configuration) -> some View {
        StyledLabel(configuration: configuration, fill: fill, text: text)
    }

    private struct StyledLabel: View {
        let configuration: Configuration
        let fill: Color
        let text: Color
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(text)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(Capsule().fill(fill))
                .contentShape(Capsule())
                .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.35)
        }
    }
}

/// Live loudness while someone speaks, a travelling wave while waiting.
private struct VoiceWaveform: View {
    @ObservedObject var meter: VoiceMeter
    let phase: VoicePhase

    var body: some View {
        if phase == .connecting || phase == .thinking {
            TimelineView(.animation(minimumInterval: 1 / 30, paused: Pulse.isReduced)) { context in
                let time = context.date.timeIntervalSinceReferenceDate
                bars { index in 0.18 + 0.2 * (sin(time * 5 - Double(index) * 0.55) + 1) / 2 }
            }
        } else {
            bars { meter.levels[$0] }
                .animation(.linear(duration: 0.06), value: meter.levels)
        }
    }

    private func bars(_ level: @escaping (Int) -> Double) -> some View {
        HStack(spacing: 2) {
            ForEach(0..<VoiceMeter.barCount, id: \.self) { index in
                Capsule()
                    .fill(color)
                    .frame(width: 3, height: 3 + 15 * level(index))
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var color: Color {
        switch phase {
        case .connecting, .thinking: return .white.opacity(0.5)
        case .speaking: return .cyan
        case .listening: return .mint.opacity(0.7)
        case .hearing: return .mint
        }
    }
}

@MainActor
enum Pulse {
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Smoothly swings between 0 and 1.
    static func value(at date: Date, period: Double) -> Double {
        guard !isReduced else { return 0.6 }
        return (sin(date.timeIntervalSinceReferenceDate * 2 * .pi / period) + 1) / 2
    }
}
