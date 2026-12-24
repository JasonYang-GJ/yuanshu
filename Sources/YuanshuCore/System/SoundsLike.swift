import Foundation

/// Recognizes a name that speech recognition wrote down slightly wrong.
///
/// Deliberately strict, because a match opens something: short names have too many neighbours
/// ("博客" sounds exactly like "播客").
enum SoundsLike {
    /// Both names must be normalized by `AppCatalog.normalize`.
    static func matches(_ heard: String, _ name: String) -> Bool {
        if let spoken = pinyin(heard) { return spoken == pinyin(name) }
        return isNearlySameSpelling(heard, name)
    }

    /// The sound without tones and without the differences many speakers do not make (zh/z, in/ing).
    /// Nil for names with fewer than three Chinese characters.
    private static func pinyin(_ text: String) -> String? {
        let chinese = text.unicodeScalars.filter { (0x4E00...0x9FFF).contains($0.value) }
        guard chinese.count >= 3 else { return nil }
        let sound = NSMutableString(string: text)
        CFStringTransform(sound, nil, kCFStringTransformMandarinLatin, false)
        CFStringTransform(sound, nil, kCFStringTransformStripDiacritics, false)
        return (sound as String).lowercased().split(separator: " ").map { syllable in
            var syllable = String(syllable)
            for initial in ["zh", "ch", "sh"] where syllable.hasPrefix(initial) {
                syllable.remove(at: syllable.index(after: syllable.startIndex))
            }
            if syllable.hasSuffix("ing") || syllable.hasSuffix("eng") { syllable.removeLast() }
            return syllable
        }.joined(separator: " ")
    }

    /// One wrong, missing or extra letter in a long Latin name. Version numbers must be right.
    private static func isNearlySameSpelling(_ a: String, _ b: String) -> Bool {
        guard min(a.count, b.count) >= 8, abs(a.count - b.count) <= 1,
              (a + b).allSatisfy(\.isASCII), a.filter(\.isNumber) == b.filter(\.isNumber) else { return false }
        let start = zip(a, b).prefix { $0 == $1 }.count
        let (restA, restB) = (a.dropFirst(start), b.dropFirst(start))
        let end = zip(restA.reversed(), restB.reversed()).prefix { $0 == $1 }.count
        return max(restA.count, restB.count) - end <= 1
    }
}
