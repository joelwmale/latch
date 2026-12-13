import Foundation

public enum MatchKind: Int, Comparable, Sendable, CustomStringConvertible {
    case fuzzy, substring, acronym, wordPrefix, prefix, exact

    public static func < (lhs: MatchKind, rhs: MatchKind) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String {
        switch self {
        case .fuzzy: "fuzzy"
        case .substring: "substring"
        case .acronym: "acronym"
        case .wordPrefix: "word-prefix"
        case .prefix: "prefix"
        case .exact: "exact"
        }
    }
}

public struct TextMatch: Sendable {
    public let kind: MatchKind
    public let score: Double
}

/// Text relevance. Tiers are spaced so that the bounded usage boost (`Ranking.maxUsageBoost`)
/// can reorder neighbouring tiers but never lift a fuzzy match over a prefix match, or
/// anything over an exact name.
public enum Matcher {
    static let exactAlias: Double = 1300
    static let exact: Double = 1200
    static let aliasPrefix: Double = 900
    static let prefix: Double = 800
    static let wordPrefix: Double = 720
    static let acronym: Double = 640
    static let substring: Double = 420
    static let fuzzyFloor: Double = 100
    static let fuzzyCeiling: Double = 350

    /// Exact or prefix only, for secondary text such as emoji keywords.
    public static func prefixMatch(_ query: NormalizedText, _ name: NormalizedText) -> TextMatch? {
        let q = query.compact
        let n = name.compact
        guard !q.isEmpty, q.count <= n.count, n[0] == q[0], n.starts(with: q) else { return nil }
        if q.count == n.count { return TextMatch(kind: .exact, score: exact) }
        return TextMatch(kind: .prefix, score: prefix + Double(q.count) / Double(n.count) * 60)
    }

    public static func match(_ query: NormalizedText, _ name: NormalizedText, isAlias: Bool = false, allowFuzzy: Bool = true) -> TextMatch? {
        let q = query.compact
        let n = name.compact
        guard !q.isEmpty, !n.isEmpty, q.count <= n.count else { return nil }
        let coverage = Double(q.count) / Double(n.count)

        if q == n {
            return TextMatch(kind: .exact, score: isAlias ? exactAlias : exact)
        }
        if n.starts(with: q) {
            return TextMatch(kind: .prefix, score: (isAlias ? aliasPrefix : prefix) + coverage * 60)
        }
        if isAlias { return nil }

        if let wordIndex = wordPrefixIndex(query, name) {
            return TextMatch(kind: .wordPrefix, score: wordPrefix + coverage * 60 - Double(min(wordIndex, 5)) * 5)
        }
        if q.count >= 2, name.initials.count >= q.count, name.initials.starts(with: q) {
            return TextMatch(kind: .acronym, score: acronym + Double(q.count) / Double(name.initials.count) * 30)
        }
        if q.count >= 2, contains(n, q) {
            return TextMatch(kind: .substring, score: substring + coverage * 80)
        }
        if allowFuzzy, q.count >= 2, let quality = fuzzyQuality(q, name) {
            return TextMatch(kind: .fuzzy, score: fuzzyFloor + (fuzzyCeiling - fuzzyFloor) * quality)
        }
        return nil
    }

    /// Index of the first later word the query is a prefix of (allowing it to run on into
    /// following words), or of the first word when every query word prefixes successive
    /// name words ("stu code" for Visual Studio Code).
    static func wordPrefixIndex(_ query: NormalizedText, _ name: NormalizedText) -> Int? {
        let q = query.compact
        for (i, start) in name.wordStarts.enumerated() where i > 0 {
            if name.compact[start...].starts(with: q) { return i }
        }
        guard query.words.count > 1 else { return nil }
        var wordIndex = 0
        var firstMatched: Int?
        for qw in query.words {
            while wordIndex < name.words.count, !name.words[wordIndex].starts(with: qw) { wordIndex += 1 }
            guard wordIndex < name.words.count else { return nil }
            if firstMatched == nil { firstMatched = wordIndex }
            wordIndex += 1
        }
        return firstMatched
    }

    static func contains(_ haystack: NormalizedText.Scalars, _ needle: NormalizedText.Scalars) -> Bool {
        guard needle.count <= haystack.count else { return false }
        for start in 0...(haystack.count - needle.count)
        where haystack[start] == needle[0] && haystack[start..<(start + needle.count)].elementsEqual(needle) {
            return true
        }
        return false
    }

    /// Best alignment of the query as a subsequence of the name, scored for word-start hits
    /// and consecutive runs, with a penalty per skipped character. The first query character
    /// must land on a word start, which removes most noise. Returns 0...1.
    static func fuzzyQuality(_ q: NormalizedText.Scalars, _ name: NormalizedText) -> Double? {
        let n = name.compact
        guard isSubsequence(q, of: n) else { return nil }
        var isStart = [Bool](repeating: false, count: n.count)
        for start in name.wordStarts { isStart[start] = true }
        let matchScore = 1.0, startBonus = 3.0, runBonus = 2.0, gapCost = 0.25
        let unreachable = -Double.infinity

        var previous = [Double](repeating: unreachable, count: n.count)
        for j in 0..<n.count where n[j] == q[0] && isStart[j] {
            previous[j] = matchScore + startBonus
        }
        for i in 1..<max(q.count, 1) {
            var current = [Double](repeating: unreachable, count: n.count)
            // Best of previous[k] + gapCost * k over k < j - 1, so a gap costs gapCost per skipped char.
            var bestWithGap = unreachable
            for j in 1..<n.count {
                if j >= 2 { bestWithGap = max(bestWithGap, previous[j - 2] + gapCost * Double(j - 2)) }
                guard n[j] == q[i] else { continue }
                let bonus = matchScore + (isStart[j] ? startBonus : 0)
                let viaRun = previous[j - 1] + runBonus
                let viaGap = bestWithGap - gapCost * Double(j - 1)
                current[j] = max(viaRun, viaGap) + bonus
            }
            previous = current
        }
        guard let best = previous.max(), best > unreachable else { return nil }
        let ceiling = Double(q.count) * (matchScore + startBonus) + Double(q.count - 1) * runBonus
        return max(0, min(1, best / ceiling))
    }

    static func isSubsequence(_ q: NormalizedText.Scalars, of n: NormalizedText.Scalars) -> Bool {
        var qi = 0
        for ch in n where qi < q.count && ch == q[qi] { qi += 1 }
        return qi == q.count
    }
}
