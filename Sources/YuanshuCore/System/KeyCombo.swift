import CoreGraphics
import Foundation

/// A parsed shortcut: modifier flags plus the keys pressed while they are held.
/// Accepts both `["cmd", "s"]` and xdotool-style `["ctrl+shift+Page_Down"]`.
public struct KeyCombo: Sendable, Equatable {
    public let modifiers: Set<String>
    public let keys: [String]

    public init?(_ raw: [String]) {
        let tokens = Self.canonicalTokens(raw)
        guard !tokens.isEmpty else { return nil }
        var modifiers = Set(tokens.filter { Self.modifierFlags[$0] != nil })
        var keys = tokens.filter { Self.modifierFlags[$0] == nil }

        // "+" and friends are the shifted form of another key.
        keys = keys.map { key in
            guard let base = Self.shiftedKeys[key] else { return key }
            modifiers.insert("shift")
            return base
        }
        guard keys.allSatisfy({ Self.keyCodes[$0] != nil }) else { return nil }
        self.modifiers = modifiers
        self.keys = keys
    }

    public var flags: CGEventFlags {
        Self.flags(for: Array(modifiers))
    }

    public var virtualKeyCodes: [CGKeyCode] {
        keys.compactMap { Self.keyCodes[$0] }
    }

    public static func flags(for modifiers: [String]) -> CGEventFlags {
        canonicalTokens(modifiers).reduce(into: CGEventFlags()) { flags, token in
            if let flag = modifierFlags[token] { flags.insert(flag) }
        }
    }

    public static func keyCode(for token: String) -> CGKeyCode? {
        canonicalTokens([token]).first.flatMap { keyCodes[$0] }
    }

    /// Lowercases, splits `a+b`, and folds aliases (`super`/`meta` → `cmd`, `Return` → `enter`).
    public static func canonicalTokens(_ raw: [String]) -> [String] {
        raw.flatMap { entry -> [String] in
            let trimmed = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if entry == " " { return ["space"] }
            if trimmed == "+" { return ["+"] }
            var parts = trimmed.split(separator: "+").map(String.init)
            if trimmed.hasSuffix("++") { parts.append("+") }
            return parts
        }
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
        .map { aliases[$0] ?? $0 }
    }

    private static let modifierFlags: [String: CGEventFlags] = [
        "cmd": .maskCommand, "ctrl": .maskControl, "alt": .maskAlternate,
        "shift": .maskShift, "fn": .maskSecondaryFn
    ]

    private static let aliases: [String: String] = [
        "command": "cmd", "meta": "cmd", "super": "cmd", "super_l": "cmd", "super_r": "cmd", "win": "cmd", "⌘": "cmd",
        "control": "ctrl", "control_l": "ctrl", "control_r": "ctrl", "⌃": "ctrl",
        "opt": "alt", "option": "alt", "alt_l": "alt", "alt_r": "alt", "⌥": "alt",
        "shift_l": "shift", "shift_r": "shift", "⇧": "shift",
        "return": "enter", "kp_enter": "enter", "escape": "esc",
        // macOS labels the backspace key "delete"; forward delete has its own name.
        "delete": "backspace", "back_space": "backspace", "forward_delete": "forwarddelete",
        "page_up": "pageup", "prior": "pageup", "page_down": "pagedown", "next": "pagedown",
        "arrowleft": "left", "arrowright": "right", "arrowup": "up", "arrowdown": "down",
        "minus": "-", "equal": "=", "plus": "+", "comma": ",", "period": ".", "slash": "/",
        "backslash": "\\", "semicolon": ";", "apostrophe": "'", "grave": "`",
        "bracketleft": "[", "bracketright": "]"
    ]

    private static let shiftedKeys: [String: String] = [
        "+": "=", "_": "-", "?": "/", "<": ",", ">": ".", ":": ";", "\"": "'", "~": "`",
        "{": "[", "}": "]", "|": "\\", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5",
        "^": "6", "&": "7", "*": "8", "(": "9", ")": "0"
    ]

    private static let keyCodes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
        "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19,
        "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "enter": 36,
        "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43,
        "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "backspace": 51, "esc": 53, "forwarddelete": 117,
        "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "left": 123, "right": 124, "down": 125, "up": 126,
        "f1": 122, "f2": 120, "f3": 99, "f4": 118, "f5": 96, "f6": 97, "f7": 98, "f8": 100,
        "f9": 101, "f10": 109, "f11": 103, "f12": 111
    ]
}
