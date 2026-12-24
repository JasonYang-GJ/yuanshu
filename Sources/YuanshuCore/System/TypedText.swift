import Foundation

/// Text that appears as if someone were typing it, while more of it may still be arriving.
public struct TypedText: Sendable, Equatable {
    public private(set) var full = ""
    private var progress = 0.0

    public init() {}

    public var shown: String { String(full.prefix(Int(progress))) }
    public var isDone: Bool { Int(progress) >= full.count }

    /// Returns true when this is a different text, which starts from the beginning.
    public mutating func update(_ text: String) -> Bool {
        let continues = !full.isEmpty && text.hasPrefix(full)
        full = text
        if !continues { progress = 0 }
        return !continues
    }

    public mutating func finish() {
        progress = Double(full.count)
    }

    /// Speeds up with the backlog, so a long answer never takes much longer than a second or two.
    public mutating func advance(by seconds: Double) {
        let waiting = Double(full.count) - progress
        progress = min(Double(full.count), progress + seconds * max(36, waiting * 2.5))
    }

    /// How long the finished text stays up.
    public var readingTime: Duration {
        .milliseconds(min(3_000 + full.count * 160, 25_000))
    }
}
