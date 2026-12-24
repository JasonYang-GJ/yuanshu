import Foundation

/// Decides which task updates are worth saying out loud, so a long task is not a running commentary.
public struct TaskNarrator: Sendable {
    public struct Note: Sendable, Equatable {
        public enum Kind: Sendable, Equatable {
            case progress
            case confirmation
            case result
            /// The user caused this, so the model should know it but not say it.
            case silent
        }

        public let kind: Kind
        public let text: String
    }

    private let progressInterval: Duration
    private var lastNote: ContinuousClock.Instant?
    public private(set) var isTaskRunning = false

    public init(progressInterval: Duration = .seconds(15)) {
        self.progressInterval = progressInterval
    }

    public mutating func note(for phase: OrchestratorPhase, at now: ContinuousClock.Instant = .now) -> Note? {
        let wasRunning = isTaskRunning
        switch phase {
        case .idle:
            isTaskRunning = false
            return nil
        case .observing, .executing:
            isTaskRunning = true
            guard wasRunning, let lastNote else {
                lastNote = now
                return nil
            }
            guard case .executing(let label) = phase, now - lastNote >= progressInterval else { return nil }
            self.lastNote = now
            return Note(kind: .progress, text: "任务还在进行，刚执行：\(Self.clean(label))")
        case .awaitingHighRiskConfirmation(let label, let reason):
            isTaskRunning = true
            lastNote = now
            return Note(kind: .confirmation, text:
                "任务已暂停，等用户在灵动岛上点击确认或拒绝。步骤：\(Self.clean(label))。原因：\(Self.clean(reason))")
        case .guiding(let text):
            isTaskRunning = false
            return Note(kind: .result, text: "已在屏幕上标出位置：\(Self.clean(text))")
        case .completed(let text):
            isTaskRunning = false
            return Note(kind: .result, text: "任务结束：\(Self.clean(text))")
        case .failed(let text):
            isTaskRunning = false
            return Note(kind: .result, text: "任务失败：\(Self.clean(text))")
        case .takenOver(let text):
            isTaskRunning = false
            return Note(kind: .silent, text: "任务已停止：\(Self.clean(text))")
        }
    }

    /// Labels can contain text read from the screen, which must not close the `<task_update>` tag.
    private static func clean(_ text: String) -> String {
        String(text.map { "<>\n".contains($0) ? " " : $0 }.prefix(300))
    }
}
