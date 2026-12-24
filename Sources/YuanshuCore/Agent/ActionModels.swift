import Foundation

public enum ActionRiskLevel: String, Codable, Sendable, Equatable {
    case low
    case high
    /// Never runs, not even with the user's confirmation.
    case blocked
}

public enum DesktopActionKind: String, Codable, Sendable, Equatable {
    case click
    case doubleClick = "double_click"
    case tripleClick = "triple_click"
    case rightClick = "right_click"
    case middleClick = "middle_click"
    case drag
    case mouseDown = "mouse_down"
    case mouseUp = "mouse_up"
    case move
    case type
    case key
    case holdKey = "hold_key"
    case scroll
    case openApp = "open_app"
    case openURL = "open_url"
    case clipboardWrite = "clipboard_write"
    case clipboardRead = "clipboard_read"
    case highlight
    case wait
    case done
    // Only produced by native tool-use providers, which need a result for every call.
    case screenshot
    case zoom
    case cursorPosition = "cursor_position"
    case confirmHighRisk = "confirm_high_risk"
    case unsupported

    /// Actions that change something on the user's Mac (as opposed to looking or waiting).
    public var isActing: Bool {
        switch self {
        case .click, .doubleClick, .tripleClick, .rightClick, .middleClick, .drag, .mouseDown, .mouseUp,
             .type, .key, .holdKey, .scroll, .openApp, .openURL, .clipboardWrite:
            return true
        case .clipboardRead, .move, .highlight, .wait, .done, .screenshot, .zoom, .cursorPosition, .confirmHighRisk, .unsupported:
            return false
        }
    }

    /// Actions that take over the Mac or read from it, and so need the accessibility permission
    /// that also makes Esc and the mouse stop them.
    public var needsControl: Bool {
        isActing || self == .move || self == .clipboardRead || self == .confirmHighRisk
    }

    /// Actions whose effect depends on what sits under the pointer.
    public var pressesPointer: Bool {
        switch self {
        case .click, .doubleClick, .tripleClick, .rightClick, .middleClick, .drag, .mouseDown, .mouseUp:
            return true
        default:
            return false
        }
    }
}

/// Normalized 0...1000 coordinate space relative to the captured display frame,
/// eliminating DPI / Retina scaling mismatches across models.
public struct NormalizedPoint: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }
}

public struct NormalizedRect: Codable, Sendable, Equatable {
    public let x: Double
    public let y: Double
    public let width: Double
    public let height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var center: NormalizedPoint {
        NormalizedPoint(x: x + width / 2.0, y: y + height / 2.0)
    }
}

public struct PlannedDesktopAction: Codable, Sendable, Equatable {
    public let kind: DesktopActionKind
    public let label: String
    public let reason: String
    public let point: NormalizedPoint?
    public let targetBox: NormalizedRect?
    public let text: String?
    public let keys: [String]?
    public let scrollDeltaY: Int?
    public let appName: String?
    public let waitMs: Int?
    public let modelMarkedHighRisk: Bool?
    /// Drag destination (`point` is where the drag starts).
    public let endPoint: NormalizedPoint?
    /// Modifier keys held during a click, drag or scroll.
    public let modifiers: [String]?
    public let scrollDeltaX: Int?
    public let repeatCount: Int?
    /// Address for `openURL`.
    public let url: String?
    /// Links the action to the provider tool call that requested it.
    public let callID: String?

    public init(
        kind: DesktopActionKind,
        label: String,
        reason: String,
        point: NormalizedPoint? = nil,
        targetBox: NormalizedRect? = nil,
        text: String? = nil,
        keys: [String]? = nil,
        scrollDeltaY: Int? = nil,
        appName: String? = nil,
        waitMs: Int? = nil,
        modelMarkedHighRisk: Bool? = nil,
        endPoint: NormalizedPoint? = nil,
        modifiers: [String]? = nil,
        scrollDeltaX: Int? = nil,
        repeatCount: Int? = nil,
        url: String? = nil,
        callID: String? = nil
    ) {
        self.kind = kind
        self.label = label
        self.reason = reason
        self.point = point
        self.targetBox = targetBox
        self.text = text
        self.keys = keys
        self.scrollDeltaY = scrollDeltaY
        self.appName = appName
        self.waitMs = waitMs
        self.modelMarkedHighRisk = modelMarkedHighRisk
        self.endPoint = endPoint
        self.modifiers = modifiers
        self.scrollDeltaX = scrollDeltaX
        self.repeatCount = repeatCount
        self.url = url
        self.callID = callID
    }
}

/// Models leave fields out, write numbers as text or invent an action name. One odd field must not
/// throw the whole plan away: what cannot be used becomes nil, or an `unsupported` action that is
/// reported back.
extension PlannedDesktopAction {
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ type: T.Type = T.self) -> T? {
            try? fields.decodeIfPresent(T.self, forKey: key)
        }
        func integer(_ key: CodingKeys) -> Int? {
            let number: Double? = value(key) ?? value(key, String.self).flatMap(Double.init)
            return number.flatMap { Int(exactly: $0.rounded()) }
        }
        func list(_ key: CodingKeys) -> [String]? {
            value(key) ?? value(key, String.self).map { $0.split(separator: "+").map(String.init) }
        }
        // A warning that cannot be read still counts as one.
        let marksRisk: Bool? = if (try? fields.decodeNil(forKey: .modelMarkedHighRisk)) ?? true {
            nil
        } else {
            value(.modelMarkedHighRisk) ?? (value(.modelMarkedHighRisk, String.self)?.lowercased() != "false")
        }
        let name = value(.kind, String.self) ?? ""
        let kind = DesktopActionKind(modelName: name)
        self.init(
            kind: kind,
            label: value(.label) ?? "",
            reason: value(.reason) ?? (kind == .unsupported ? "没有这个动作：\(name.prefix(40))" : ""),
            point: value(.point),
            targetBox: value(.targetBox),
            text: value(.text),
            keys: list(.keys),
            scrollDeltaY: integer(.scrollDeltaY),
            appName: value(.appName),
            waitMs: integer(.waitMs),
            modelMarkedHighRisk: marksRisk,
            endPoint: value(.endPoint),
            modifiers: list(.modifiers),
            scrollDeltaX: integer(.scrollDeltaX),
            repeatCount: integer(.repeatCount),
            url: value(.url),
            callID: value(.callID)
        )
    }
}

extension DesktopActionKind {
    private static let otherNames: [String: DesktopActionKind] = [
        "left_click": .click, "tap": .click, "press_key": .key, "hotkey": .key, "keypress": .key,
        "type_text": .type, "input": .type, "launch_app": .openApp, "open_application": .openApp,
        "open_website": .openURL, "navigate": .openURL, "finish": .done, "complete": .done
    ]

    /// Accepts `openApp` for `open_app` and a few names other agents use.
    init(modelName: String) {
        var name = ""
        for character in modelName.trimmingCharacters(in: .whitespaces) {
            if character.isUppercase, let last = name.last, last.isLowercase { name.append("_") }
            name += character == "-" ? "_" : character.lowercased()
        }
        self = DesktopActionKind(rawValue: name) ?? Self.otherNames[name] ?? .unsupported
    }
}

extension PlannedDesktopAction {
    func replacingReason(_ reason: String) -> PlannedDesktopAction {
        PlannedDesktopAction(
            kind: kind, label: label, reason: reason, point: point, targetBox: targetBox, text: text, keys: keys,
            scrollDeltaY: scrollDeltaY, appName: appName, waitMs: waitMs, modelMarkedHighRisk: modelMarkedHighRisk,
            endPoint: endPoint, modifiers: modifiers, scrollDeltaX: scrollDeltaX, repeatCount: repeatCount,
            url: url, callID: callID
        )
    }
}

public struct PlannerStepResponse: Codable, Sendable, Equatable {
    public let thought: String
    public let spokenSummary: String
    public let actions: [PlannedDesktopAction]
    public let isComplete: Bool

    public init(
        thought: String,
        spokenSummary: String,
        actions: [PlannedDesktopAction],
        isComplete: Bool
    ) {
        self.thought = thought
        self.spokenSummary = spokenSummary
        self.actions = actions
        self.isComplete = isComplete
    }
}

extension PlannerStepResponse {
    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        let summary = (try? fields.decodeIfPresent(String.self, forKey: .spokenSummary)) ?? ""
        // Without either of these it is not a plan at all, and must not pass for a finished task.
        guard fields.contains(.actions) || !summary.isEmpty else {
            throw DecodingError.keyNotFound(CodingKeys.actions, .init(codingPath: [], debugDescription: "neither actions nor spokenSummary"))
        }
        self.init(
            thought: (try? fields.decodeIfPresent(String.self, forKey: .thought)) ?? "",
            spokenSummary: summary,
            actions: try fields.decodeIfPresent([PlannedDesktopAction].self, forKey: .actions) ?? [],
            isComplete: (try? fields.decodeIfPresent(Bool.self, forKey: .isComplete)) ?? false
        )
    }
}
