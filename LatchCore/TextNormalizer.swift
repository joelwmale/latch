import Foundation

/// A string folded for matching: case, diacritics and width ignored, split into words.
/// Stored as Unicode scalar values because comparing `Character`s is too slow per keystroke.
public struct NormalizedText: Hashable, Sendable {
    public typealias Scalars = [UInt32]

    public let original: String
    /// Folded words joined by single spaces.
    public let folded: String
    /// Folded words joined with no separator.
    public let compact: Scalars
    public let words: [Scalars]
    /// Offsets into `compact` where each word starts.
    public let wordStarts: [Int]
    public let initials: Scalars

    public init(_ text: String) {
        original = text
        let words = NormalizedText.splitWords(text).map(NormalizedText.fold).filter { !$0.isEmpty }
        folded = words.joined(separator: " ")
        self.words = words.map { $0.unicodeScalars.map(\.value) }
        var compact: Scalars = []
        var starts: [Int] = []
        for word in self.words {
            starts.append(compact.count)
            compact.append(contentsOf: word)
        }
        self.compact = compact
        wordStarts = starts
        initials = self.words.compactMap(\.first)
    }

    public var isEmpty: Bool { compact.isEmpty }

    static func fold(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
    }

    /// Splits on anything that is not a letter or digit, and on lower-to-upper camel-case
    /// boundaries, so "TablePlus" and "zoom.us" match per word.
    static func splitWords(_ text: String) -> [String] {
        var words: [String] = []
        var current = ""
        var previous: Character?
        for ch in text {
            guard ch.isLetter || ch.isNumber else {
                if !current.isEmpty { words.append(current); current = "" }
                previous = nil
                continue
            }
            if let p = previous, p.isLowercase, ch.isUppercase, !current.isEmpty {
                words.append(current)
                current = ""
            }
            current.append(ch)
            previous = ch
        }
        if !current.isEmpty { words.append(current) }
        return words
    }
}
