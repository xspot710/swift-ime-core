import Foundation

public struct CodeEntry: Codable, Hashable {
    public var code: String
    public var text: String
    public init(_ code: String, _ text: String) { self.code = code; self.text = text }
}
/// Optional per-code hints supplied by the caller.
public enum CodeKind: UInt8, Codable {
    case recommended = 0      // 建議碼, already the shortest
    case recommendedFull = 1  // 建議的全碼, but a 簡碼 exists
    case quick = 2            // 簡碼
    case alternate = 3        // 容錯碼 and other non-recommended codes
}
public struct LexiconData: Codable {
    public var entries: [CodeEntry]
    public var frequencies: [String: Double]
    public var bigrams: [String: Double]
    /// Optional code kinds keyed by `LexiconData.key(code, text)`. May be empty.
    public var codeKinds: [String: CodeKind] = [:]
    /// Extra cost for reaching a text through a given code, set by `shortestCodesOnly`.
    public var penalties: [String: Double] = [:]
    enum CodingKeys: String, CodingKey { case entries, frequencies, bigrams }
    public init(entries: [CodeEntry], frequencies: [String: Double] = [:], bigrams: [String: Double] = [:], codeKinds: [String: CodeKind] = [:]) {
        self.entries = entries; self.frequencies = frequencies; self.bigrams = bigrams; self.codeKinds = codeKinds
    }
    public static func key(_ code: String, _ text: String) -> String { code + "\t" + text }
    public func kind(_ entry: CodeEntry) -> CodeKind? { codeKinds[Self.key(entry.code, entry.text)] }
    /// Lower is preferred when one text has several codes: 建議碼, then 簡碼, unknown, 容錯碼.
    public func preference(_ entry: CodeEntry) -> Int {
        switch kind(entry) { case .recommended?, .recommendedFull?: return 0; case .quick?: return 1; case nil: return 2; case .alternate?: return 3 }
    }
    /// Cost of a non-recommended code that only 最簡碼 mode applies.
    public static let nonRecommendedPenalty = 1.0

    /// Selection keys for later candidates sharing the same base code.
    public static let selectionKeys = Array("vrsfwlcb")
    /// Return a selectable code and the actual keystroke count for each entry.
    public static func typedCodes(_ entries: [CodeEntry]) -> [String: (code: String, length: Int)] {
        var position: [String: Int] = [:], count: [String: Int] = [:]
        for e in entries where position[key(e.code, e.text)] == nil {
            position[key(e.code, e.text)] = count[e.code, default: 0]; count[e.code, default: 0] += 1
        }
        var result: [String: (code: String, length: Int)] = [:]
        for (k, rank) in position {
            let parts = k.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            let code = String(parts[0]), text = String(parts[1])
            if rank == 0 { result[k] = (code, code.count); continue }
            if rank <= selectionKeys.count {
                let picked = code + String(selectionKeys[rank - 1])
                if position[key(picked, text)] != nil { result[k] = (picked, picked.count); continue }
            }
            result[k] = (code, code.count + 1)
        }
        return result
    }

    /// Prefer the shortest usable code, counting selection keystrokes.
    /// When available, caller-provided ranking hints break ties.
    public func shortestCodesOnly(preferRecommended: Bool = true) -> LexiconData {
        var seenPerCode: [String: Int] = [:]
        let ranked: [(entry: CodeEntry, rank: Int)] = entries.map { e in
            let rank = seenPerCode[e.code, default: 0]; seenPerCode[e.code] = rank + 1
            return (e, rank)
        }
        var best: [String: (rank: Int, length: Int)] = [:]
        for (e, rank) in ranked {
            let key = (rank: rank, length: e.code.count)
            if let current = best[e.text], (current.rank, current.length) <= (key.rank, key.length) { continue }
            best[e.text] = key
        }
        // Official rule: shortest 建議碼/簡碼 per text, counting the selection key.
        let typed = Self.typedCodes(entries)
        var officialLength: [String: Int] = [:]
        if !codeKinds.isEmpty {
            for e in entries {
                guard let k = kind(e), k == .recommended || k == .quick, let t = typed[Self.key(e.code, e.text)] else { continue }
                officialLength[e.text] = min(officialLength[e.text] ?? .max, t.length)
            }
        }
        var copy = self
        copy.entries = []; copy.penalties = [:]
        var keptRecommended: Set<String> = [], added: Set<String> = []
        for item in ranked {
            var e = item.entry
            if let length = officialLength[e.text] {
                guard let k = kind(e), k == .recommended || k == .quick, let t = typed[Self.key(e.code, e.text)], t.length == length else { continue }
                if t.code != e.code {
                    e = CodeEntry(t.code, e.text)
                    if copy.kind(e).map({ $0 == .alternate || ($0 == .quick && k == .recommended) }) ?? true { copy.codeKinds[Self.key(e.code, e.text)] = k }
                }
                if k == .recommended { keptRecommended.insert(e.text) }
            } else {
                guard let b = best[e.text], b.rank == item.rank, b.length == e.code.count else { continue }
                if preferRecommended, kind(e) == .alternate { copy.penalties[Self.key(e.code, e.text)] = Self.nonRecommendedPenalty }
            }
            if added.insert(Self.key(e.code, e.text)).inserted { copy.entries.append(e) }
        }
        if preferRecommended {
            for e in copy.entries where keptRecommended.contains(e.text) && copy.kind(e) == .quick {
                copy.penalties[Self.key(e.code, e.text)] = Self.nonRecommendedPenalty
            }
        }
        return copy
    }
}
public enum ImportError: Error, LocalizedError {
    case invalid(String)
    public var errorDescription: String? { if case .invalid(let s) = self { return s }; return nil }
}
public enum CINParser {
    public static let alphabet = Set("abcdefghijklmnopqrstuvwxyz,.'[];`/-=\\")
    public static func parse(_ source: String) throws -> [CodeEntry] {
        var active = false, ended = false, result: [CodeEntry] = [], seen = Set<CodeEntry>()
        for (index, raw) in source.replacingOccurrences(of: "\u{feff}", with: "").components(separatedBy: .newlines).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let fields = line.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if fields.prefix(2) == ["%chardef", "begin"] { active = true; continue }
            if fields.prefix(2) == ["%chardef", "end"] { ended = true; active = false; break }
            guard active else { continue }
            guard fields.count >= 2 else { throw ImportError.invalid("第 \(index+1) 行缺少字碼或文字") }
            let code = fields[0].lowercased(), value = fields[1]
            guard !code.isEmpty, code.count <= 16, code.allSatisfy({ alphabet.contains($0) }), value.count <= 32 else {
                throw ImportError.invalid("第 \(index+1) 行包含不支援的字碼（最多 16 碼）或過長文字")
            }
            let entry = CodeEntry(code, value)
            if seen.insert(entry).inserted { result.append(entry) }
            if result.count > 300_000 { throw ImportError.invalid("碼表超過 300,000 筆上限") }
        }
        guard ended, !result.isEmpty else { throw ImportError.invalid("找不到完整的 %chardef 區段或碼表為空") }
        return result
    }
    public static func frequencies(_ source: String) throws -> [String: Double] {
        var result: [String: Double] = [:]
        for raw in source.components(separatedBy: .newlines) {
            if raw.isEmpty || raw.hasPrefix("#") { continue }
            let f = raw.split(separator: "\t", omittingEmptySubsequences: false)
            guard f.count == 2, !f[0].isEmpty, f[0].count <= 32, let n = Double(f[1]), n.isFinite, n > 0 else {
                throw ImportError.invalid("詞庫格式須為：詞語<TAB>正數詞頻")
            }
            result[String(f[0])] = min(n, 1e12)
        }
        return result
    }
}

final class TrieNode {
    var children: [Character: TrieNode] = [:]
    var entries: [CodeEntry] = []
    var completions: [CodeEntry] = []
}
struct WordLanguageState {
    var tail: [Character] = []
    var scores: [Double] = [0]
    var score: Double { scores.last! }
}
public final class Lexicon {
    public let data: LexiconData
    let root = TrieNode()
    public let maxCodeLength: Int
    public let maxWordLength: Int
    private let logFrequencyTotal: Double
    private var next: [String: [(String, Double)]] = [:]
    private var firstLastIndex: [String: [CodeEntry]] = [:]
    private var codesByText: [String: [String]] = [:]
    public init(_ data: LexiconData) {
        self.data = data
        maxCodeLength = min(16, data.entries.map { $0.code.count }.max() ?? 4)
        maxWordLength = min(12, data.frequencies.keys.map(\.count).max() ?? 2)
        logFrequencyTotal = log(max(1, data.frequencies.values.reduce(0, +)))
        for entry in data.entries {
            var node = root
            for ch in entry.code {
                if node.children[ch] == nil { node.children[ch] = TrieNode() }
                node = node.children[ch]!
                node.completions.append(entry)
            }
            node.entries.append(entry)
        }
        func sort(_ node: TrieNode) {
            node.completions.sort {
                let a = data.frequencies[$0.text] ?? 1, b = data.frequencies[$1.text] ?? 1
                if a != b { return a > b }
                // Same text: keep its unpenalized (recommended) code rather than the alphabetically first.
                let pa = (self.penaltyOf($0), data.preference($0)), pb = (self.penaltyOf($1), data.preference($1))
                if pa != pb { return pa < pb }
                if $0.code.count != $1.code.count { return $0.code.count < $1.code.count }
                return $0.code == $1.code ? $0.text < $1.text : $0.code < $1.code
            }
            var seen = Set<String>()
            node.completions = Array(node.completions.filter { seen.insert($0.text).inserted }.prefix(Self.completionLimit))
            for child in node.children.values { sort(child) }
        }
        sort(root)
        for entry in data.entries where entry.text.count == 1 { codesByText[entry.text, default: []].append(entry.code) }
        for entry in data.entries where entry.code.count >= 3 {
            firstLastIndex[String([entry.code.first!, entry.code.last!]), default: []].append(entry)
        }
        for key in Array(firstLastIndex.keys) {
            var seen = Set<String>()
            firstLastIndex[key] = Array(firstLastIndex[key]!.sorted {
                let a = data.frequencies[$0.text] ?? 1, b = data.frequencies[$1.text] ?? 1
                if a != b { return a > b }
                // Same text: keep its unpenalized (recommended) code rather than the alphabetically first.
                let pa = (self.penaltyOf($0), data.preference($0)), pb = (self.penaltyOf($1), data.preference($1))
                if pa != pb { return pa < pb }
                if $0.code.count != $1.code.count { return $0.code.count < $1.code.count }
                return $0.code == $1.code ? $0.text < $1.text : $0.code < $1.code
            }.filter { seen.insert($0.text).inserted }.prefix(Self.completionLimit))
        }
        for (word, frequency) in data.frequencies where word.count > 1 && word.count <= 12 {
            for i in 1..<word.count {
                let prefix = String(word.prefix(i)), suffix = String(word.dropFirst(i))
                next[prefix, default: []].append((suffix, frequency))
            }
        }
        for key in Array(next.keys) { next[key] = Array(next[key]!.sorted { $0.1 > $1.1 }.prefix(12)) }
    }
    func node(_ code: String) -> TrieNode? {
        var node = root
        for ch in code { guard let child = node.children[ch] else { return nil }; node = child }
        return node
    }
    /// Abbreviation candidates kept per key prefix / first+last pair, most frequent first.
    static let completionLimit = 32
    private func penaltyOf(_ e: CodeEntry) -> Double { data.penalties[LexiconData.key(e.code, e.text)] ?? 0 }
    public func exact(_ code: String) -> [CodeEntry] { node(code)?.entries ?? [] }
    /// Every code of a single character.
    public func codes(for text: String) -> [String] { codesByText[text] ?? [] }
    /// Characters that continue a dictionary word ending the given text (厲 → 害 for 厲害).
    public func wordContinuations(after text: String) -> [String] {
        memoLock.lock(); defer { memoLock.unlock() }
        if let cached = continuationMemo[text] { return cached }
        let result = computeContinuations(text)
        if continuationMemo.count > 20_000 { continuationMemo.removeAll(keepingCapacity: true) }
        continuationMemo[text] = result
        return result
    }
    private var continuationMemo: [String: [String]] = [:]
    private let memoLock = NSLock()
    private func computeContinuations(_ text: String) -> [String] {
        var seen = Set<String>(), result: [String] = []
        for n in stride(from: min(3, text.count), through: 1, by: -1) {
            for (suffix, _) in next[String(text.suffix(n))] ?? [] {
                if let first = suffix.first, seen.insert(String(first)).inserted { result.append(String(first)) }
            }
        }
        return result
    }
    /// Extra cost of reaching `entry.text` through `entry.code` (0 unless 最簡碼 set one).
    public func penalty(_ entry: CodeEntry) -> Double {
        data.penalties.isEmpty ? 0 : data.penalties[LexiconData.key(entry.code, entry.text)] ?? 0
    }
    /// Entries whose full code (3+ keys) starts and ends with the two given keys.
    public func firstLast(_ code: String) -> [CodeEntry] { firstLastIndex[code] ?? [] }
    /// Incremental Viterbi word segmentation: overlapping words cannot all earn rewards.
    /// Scores are log unigram probabilities; unknown single characters use a small floor.
    func extendingLanguage(_ state: WordLanguageState, with added: String) -> WordLanguageState {
        let chars = state.tail + Array(added), offset = state.tail.count
        var result = state.scores
        guard offset < chars.count else { return state }
        for end in (offset+1)...chars.count {
            var best = -Double.infinity
            for size in 1...min(maxWordLength, end) {
                let word = String(chars[(end-size)..<end])
                guard size == 1 || data.frequencies[word] != nil else { continue }
                let logProbability = log(max(0.1, data.frequencies[word] ?? 0.1)) - logFrequencyTotal
                best = max(best, result[end-size] + logProbability)
            }
            result.append(best)
        }
        let retained = min(maxWordLength-1, chars.count)
        return WordLanguageState(tail: Array(chars.suffix(retained)), scores: Array(result.suffix(retained+1)))
    }
    public func predictions(after context: String, limit: Int = 12) -> [String] {
        var scores: [String: Double] = [:]
        for n in 1...max(1, min(context.count, 8)) {
            let suffix = String(context.suffix(n))
            for (word, freq) in next[suffix] ?? [] { scores[word] = max(scores[word] ?? 0, log1p(freq) + Double(n) * 2) }
        }
        return scores.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.prefix(limit).map(\.key)
    }
}
