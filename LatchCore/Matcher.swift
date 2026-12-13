import Foundation

public enum MatchKind: Int, Comparable, Sendable, CustomStringConvertible {
    case fuzzy, typo, substring, acronym, wordPrefix, prefix, exact

    public static func < (lhs: MatchKind, rhs: MatchKind) -> Bool { lhs.rawValue < rhs.rawValue }

    public var description: String {
        switch self {
        case .fuzzy: "fuzzy"
        case .typo: "typo"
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
    static let typo: Double = 360
    /// Shorter queries have too many one-edit neighbours to be useful.
    static let typoMinimumLength = 4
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
        guard !q.isEmpty, !n.isEmpty else { return nil }
        let coverage = Double(q.count) / Double(n.count)
        let fits = q.count <= n.count

        if fits {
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
        }
        guard allowFuzzy, !isAlias else { return nil }
        if q.count >= typoMinimumLength, let wordIndex = typoWordIndex(q, name) {
            return TextMatch(kind: .typo, score: typo + min(1, coverage) * 50 - Double(min(wordIndex, 5)) * 5)
        }
        if fits, q.count >= 2, let quality = fuzzyQuality(q, name) {
            return TextMatch(kind: .fuzzy, score: fuzzyFloor + (fuzzyCeiling - fuzzyFloor) * quality)
        }
        return nil
    }

    /// Index of the first word (0 = the whole name) whose start is within one edit
    /// (insert, delete, substitute or swap adjacent letters) of the query.
    static func typoWordIndex(_ q: NormalizedText.Scalars, _ name: NormalizedText) -> Int? {
        let n = name.compact
        for (index, start) in name.wordStarts.enumerated() {
            let remaining = n.count - start
            guard remaining >= q.count - 1 else { continue }
            // Cheap filter: one edit leaves the first or second letter in place.
            let first = n[start]
            guard first == q[0] || first == q[1] || (remaining > 1 && n[start + 1] == q[0]) else { continue }
            if withinOneEdit(q, n, from: start) { return index }
        }
        return nil
    }

    /// Whether some prefix of `n[start...]` is at most one edit from `q`: a substitution,
    /// an adjacent swap, or one letter missing or extra. Linear, with no allocation, because
    /// it runs against every name that matched nothing better.
    static func withinOneEdit(_ q: NormalizedText.Scalars, _ n: NormalizedText.Scalars, from start: Int) -> Bool {
        let available = n.count - start
        // Same length: one substitution or one swap.
        if available >= q.count {
            var i = 0
            while i < q.count, q[i] == n[start + i] { i += 1 }
            if i == q.count { return true }
            if q[(i + 1)...].elementsEqual(n[(start + i + 1)..<(start + q.count)]) { return true }
            if i + 1 < q.count, q[i] == n[start + i + 1], q[i + 1] == n[start + i],
               q[(i + 2)...].elementsEqual(n[(start + i + 2)..<(start + q.count)]) { return true }
        }
        // The query has an extra letter: dropping one of its letters gives a prefix.
        if available >= q.count - 1 {
            var i = 0
            while i < q.count - 1, q[i] == n[start + i] { i += 1 }
            if q[(i + 1)...].elementsEqual(n[(start + i)..<(start + q.count - 1)]) { return true }
        }
        // The query is missing a letter: the prefix one longer, minus one letter, is the query.
        if available >= q.count + 1 {
            var i = 0
            while i < q.count, q[i] == n[start + i] { i += 1 }
            if q[i...].elementsEqual(n[(start + i + 1)..<(start + q.count + 1)]) { return true }
        }
        return false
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
