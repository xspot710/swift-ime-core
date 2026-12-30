import Foundation

public enum InputMode: String, Codable, CaseIterable { case traditional, smart }
public struct EngineOptions: Codable {
    public var mode: InputMode = .smart
    public var fuzzy = true
    public var predictionStrength: Double = 0.6
    public var learning = false
    public var beamWidth = 24
    public var pauseSegmentation = true
    public var pauseThreshold: Double = 0.45
    /// Abbreviation aids for smart mode. With both off, only full (table) codes match.
    public var prefixAbbreviation = true
    public var firstLastAbbreviation = true
    /// Each character accepts only its shortest (quick) code. Applied when the lexicon loads.
    public var shortestCodeOnly = false
    /// 最簡碼: when a 簡碼 and a 建議碼 have the same length (進 jwn / vwn), rank the 建議碼 first.
    public var preferRecommendedCode = true
    public init() {}
    enum CodingKeys: String, CodingKey { case mode, fuzzy, predictionStrength, learning, beamWidth, pauseSegmentation, pauseThreshold, prefixAbbreviation, firstLastAbbreviation, shortestCodeOnly, preferRecommendedCode }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        mode = try c.decodeIfPresent(InputMode.self, forKey: .mode) ?? .smart
        fuzzy = try c.decodeIfPresent(Bool.self, forKey: .fuzzy) ?? true
        predictionStrength = try c.decodeIfPresent(Double.self, forKey: .predictionStrength) ?? 0.6
        learning = try c.decodeIfPresent(Bool.self, forKey: .learning) ?? false
        beamWidth = try c.decodeIfPresent(Int.self, forKey: .beamWidth) ?? 24
        pauseSegmentation = try c.decodeIfPresent(Bool.self, forKey: .pauseSegmentation) ?? true
        pauseThreshold = try c.decodeIfPresent(Double.self, forKey: .pauseThreshold) ?? 0.45
        prefixAbbreviation = try c.decodeIfPresent(Bool.self, forKey: .prefixAbbreviation) ?? true
        firstLastAbbreviation = try c.decodeIfPresent(Bool.self, forKey: .firstLastAbbreviation) ?? true
        shortestCodeOnly = try c.decodeIfPresent(Bool.self, forKey: .shortestCodeOnly) ?? false
        preferRecommendedCode = try c.decodeIfPresent(Bool.self, forKey: .preferRecommendedCode) ?? true
    }
}
public enum MatchKind: String, Codable { case exact, reduced, correction }
public struct Segment: Hashable {
    public let range: Range<Int>
    public let code: String
    public let text: String
    public let kind: MatchKind
    public init(range: Range<Int>, code: String, text: String, kind: MatchKind) {
        self.range = range; self.code = code; self.text = text; self.kind = kind
    }
}
public struct Candidate: Hashable {
    public let segments: [Segment]
    public let score: Double
    public let text: String
    public let corrected: Bool
    public let reduced: Bool
    public init(segments: [Segment], score: Double) {
        self.segments = segments; self.score = score
        text = segments.map(\.text).joined()
        corrected = segments.contains { $0.kind == .correction }
        reduced = segments.contains { $0.kind == .reduced }
    }
    private init(segments: [Segment], score: Double, text: String, corrected: Bool, reduced: Bool) {
        self.segments = segments; self.score = score; self.text = text; self.corrected = corrected; self.reduced = reduced
    }
    func appending(_ segment: Segment, score: Double) -> Candidate {
        Candidate(segments: segments + [segment], score: score, text: text + segment.text,
                  corrected: corrected || segment.kind == .correction, reduced: reduced || segment.kind == .reduced)
    }
}
public final class QueryCancellation {
    private let lock = NSLock()
    private var cancelled = false
    public init() {}
    public func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}
public struct TouchHint {
    // Relative likelihoods measured from a touch in keyboard-wide key units; never persisted.
    public let alternatives: [Character: Double]
    public init(alternatives: [Character: Double]) { self.alternatives = alternatives }
}
public final class InputEngine {
    public let lexicon: Lexicon
    public let personal: PersonalStore?
    public init(lexicon: Lexicon, personal: PersonalStore? = nil) { self.lexicon = lexicon; self.personal = personal }
    public static let maximumInputLength = 64
    private struct Edge { let entry: CodeEntry; let kind: MatchKind; let cost: Double }
    /// Abbreviations are deliberate shortcuts, so keep the penalty small enough that
    /// word frequency can outweigh a coincidental exact code (zp: 幾步 over 幾第).
    static func abbreviationCost(missing: Int) -> Double { 0.85 + Double(missing) * 0.15 }
    /// A pause inside one character's code is usually hesitation, not a boundary.
    static let pauseCrossingCost = 1.2
    /// Options kept per key group. Too few drops rarer characters before the word model can
    /// rescue them (no → 害 in 好厲害).
    static let edgeLimit = 48
    /// Extra beam slots for paths that start a word the next keys can continue.
    static let wordStartSlots = 4
    /// The cheapest way `fragment` spells or abbreviates one known character.
    private func match(_ fragment: String, text: String, options: EngineOptions) -> Edge? {
        var best: Edge?
        for code in lexicon.codes(for: text) {
            let entry = CodeEntry(code, text), penalty = lexicon.penalty(entry)
            var edge: Edge?
            if code == fragment { edge = Edge(entry: entry, kind: .exact, cost: penalty) }
            else if options.prefixAbbreviation, fragment.count >= 2, code.count > fragment.count, code.hasPrefix(fragment) {
                edge = Edge(entry: entry, kind: .reduced, cost: Self.abbreviationCost(missing: code.count-fragment.count) + penalty)
            } else if options.firstLastAbbreviation, fragment.count == 2, code.count >= 3, code.first == fragment.first, code.last == fragment.last {
                edge = Edge(entry: entry, kind: .reduced, cost: Self.abbreviationCost(missing: code.count-2) + penalty)
            }
            // Ties go to the recommended code (害: nho over nfo).
            func rank(_ e: Edge) -> (Double, Int) { (e.cost, lexicon.data.preference(e.entry)) }
            if let edge, best.map({ rank(edge) < rank($0) }) ?? true { best = edge }
        }
        return best
    }
    private func matches(_ code: String, prefix: Bool, firstLast: Bool, fuzzy: Bool, touches: [TouchHint]) -> [Edge] {
        var edges = lexicon.exact(code).map { Edge(entry: $0, kind: .exact, cost: lexicon.penalty($0)) }
        if prefix, code.count >= 2, let node = lexicon.node(code) {
            edges += node.completions.filter { $0.code != code }.map { Edge(entry: $0, kind: .reduced, cost: Self.abbreviationCost(missing: $0.code.count-code.count) + lexicon.penalty($0)) }
        }
        // First + last key of a full code of three or more keys, e.g. efg → eg.
        if firstLast, code.count == 2 {
            edges += lexicon.firstLast(code).map { Edge(entry: $0, kind: .reduced, cost: Self.abbreviationCost(missing: $0.code.count-2) + lexicon.penalty($0)) }
        }
        if fuzzy, code.count >= 2 {
            // One edit only. Traverse the trie with a Levenshtein row; prune distance > 1.
            let chars = Array(code)
            func walk(_ node: TrieNode, _ previous: [Int], _ prefix: String) {
                for (key, child) in node.children {
                    var row = [previous[0]+1]
                    for j in 1...chars.count {
                        row.append(min(row[j-1]+1, previous[j]+1, previous[j-1]+(chars[j-1] == key ? 0 : 1)))
                    }
                    let path = prefix + String(key)
                    if row.last == 1 {
                        var cost = 4.0
                        if path.count == chars.count {
                            for (i, pair) in zip(chars, path).enumerated() where pair.0 != pair.1 {
                                cost = Self.neighbors[pair.0, default: ""].contains(pair.1) ? 2.7 : 4.5
                                if touches.indices.contains(i), let p = touches[i].alternatives[pair.1] { cost -= min(1, max(0, p)) }
                            }
                        }
                        edges += child.entries.prefix(8).map { Edge(entry: $0, kind: .correction, cost: cost) }
                    }
                    if row.min()! <= 1 && path.count < min(lexicon.maxCodeLength, chars.count+1) { walk(child, row, path) }
                }
            }
            walk(lexicon.root, Array(0...chars.count), "")
        }
        let ordered = edges.sorted {
            if $0.cost != $1.cost { return $0.cost < $1.cost }
            let a = lexicon.data.frequencies[$0.entry.text] ?? 1, b = lexicon.data.frequencies[$1.entry.text] ?? 1
            if a != b { return a > b }
            return $0.entry.text == $1.entry.text ? $0.entry.code < $1.entry.code : $0.entry.text < $1.entry.text
        }
        var seen = Set<String>()
        return Array(ordered.filter { seen.insert($0.entry.text).inserted }.prefix(Self.edgeLimit))
    }
    private struct Path {
        let candidate: Candidate
        let language: WordLanguageState
    }
    public func candidates(for input: String, context: String = "", options: EngineOptions = .init(), touches: [TouchHint] = [], locks: [Segment] = [], pauseHints: [Int: Double] = [:], cancellation: QueryCancellation? = nil) -> [Candidate] {
        let parsed = ParsedComposition(input), code = parsed.code, chars = Array(code)
        guard !chars.isEmpty, chars.count <= Self.maximumInputLength, chars.allSatisfy({ CINParser.alphabet.contains($0) }) else { return [] }
        if options.mode == .traditional {
            return lexicon.exact(code).map { Candidate(segments: [Segment(range: 0..<chars.count, code: $0.code, text: $0.text, kind: .exact)], score: 0) }
        }
        let width = min(64, max(8, options.beamWidth)), strength = min(1, max(0, options.predictionStrength))
        let contextTail = String(context.suffix(8))
        let initialLanguage = lexicon.extendingLanguage(WordLanguageState(), with: contextTail)
        var beams = Array(repeating: [Path](), count: chars.count+1)
        beams[0] = [Path(candidate: Candidate(segments: [], score: 0), language: initialLanguage)]
        let pauses = options.pauseSegmentation ? pauseHints.filter { $0.key > 0 && $0.key < chars.count && $0.value.isFinite } : [:]
        var edgeCache: [String: [Edge]] = [:], continuationCache: [String: [Edge]] = [:], leadsCache: [String: Bool] = [:]
        func order(_ a: Candidate, _ b: Candidate) -> Bool {
            if a.corrected != b.corrected { return !a.corrected }
            if a.score != b.score { return a.score > b.score }
            return a.text < b.text
        }
        func prune(_ paths: [Path]) -> [Path] {
            var seen = Set<String>()
            let unique = paths.sorted { order($0.candidate, $1.candidate) }.filter { seen.insert($0.candidate.text).inserted }
            let corrections = Array(unique.filter { $0.candidate.corrected }.prefix(6))
            let precise = Array(unique.filter { !$0.candidate.corrected }.prefix(width-corrections.count))
            return precise + corrections
        }
        /// One-step lookahead: a path whose tail starts a dictionary word (好厲 → 厲害) can look
        /// weak until the next character arrives. If the upcoming keys can spell or abbreviate
        /// that next character, keep a few such paths that plain pruning would drop.
        func keepingWordStarts(_ kept: [Path], from all: [Path], at start: Int) -> [Path] {
            guard strength > 0, all.count > kept.count else { return kept }
            var texts = Set(kept.map(\.candidate.text)), extras: [Path] = []
            let fragments = (1...min(lexicon.maxCodeLength, chars.count-start)).compactMap { length -> String? in
                let range = start..<start+length
                return parsed.boundaries.contains(where: { range.lowerBound < $0 && $0 < range.upperBound }) ? nil : String(chars[range])
            }
            for path in all.sorted(by: { order($0.candidate, $1.candidate) }) where !path.candidate.corrected {
                guard extras.count < Self.wordStartSlots else { break }
                guard !texts.contains(path.candidate.text) else { continue }
                let tail = String((contextTail + path.candidate.text).suffix(3))
                let key = "\(start)\u{1}" + tail
                let leads: Bool
                if let cached = leadsCache[key] { leads = cached }
                else {
                    let next = lexicon.wordContinuations(after: tail)
                    leads = fragments.contains { fragment in next.contains { match(fragment, text: $0, options: options) != nil } }
                    leadsCache[key] = leads
                }
                guard leads else { continue }
                texts.insert(path.candidate.text); extras.append(path)
            }
            return kept + extras
        }
        for start in 0..<chars.count {
            if cancellation?.isCancelled == true { return [] }
            beams[start] = keepingWordStarts(prune(beams[start]), from: beams[start], at: start)
            if beams[start].isEmpty { continue }
            for length in 1...min(lexicon.maxCodeLength+1, chars.count-start) {
                if cancellation?.isCancelled == true { return [] }
                let range = start..<start+length
                if parsed.boundaries.contains(where: { range.lowerBound < $0 && $0 < range.upperBound }) { continue }
                let intersecting = locks.filter { $0.range.overlaps(range) }
                if intersecting.contains(where: { $0.range != range }) { continue }
                let fragment = String(chars[range])
                let hints = touches.count >= range.upperBound ? Array(touches[range]) : []
                let edges: [Edge]
                if let locked = intersecting.first {
                    edges = [Edge(entry: CodeEntry(locked.code, locked.text), kind: locked.kind, cost: 0)]
                } else {
                    if hints.isEmpty, let cached = edgeCache[fragment] { edges = cached }
                    else {
                        edges = matches(fragment, prefix: options.prefixAbbreviation, firstLast: options.firstLastAbbreviation, fuzzy: options.fuzzy && strength > 0, touches: hints)
                        if hints.isEmpty { edgeCache[fragment] = edges }
                    }
                }
                let crossedPause = pauses.reduce(0.0) { sum, item in
                    sum + (range.lowerBound < item.key && item.key < range.upperBound ? min(1, max(0, item.value)) : 0)
                }
                func extend(_ edge: Edge, from state: Path) {
                        let path = state.candidate
                        // At most one correction per composition to prevent aggressive rewriting.
                        if path.corrected && edge.kind == .correction { return }
                        let text = path.text + edge.entry.text
                        let language = lexicon.extendingLanguage(state.language, with: edge.entry.text)
                        var score = path.score - 0.15 - edge.cost * 0.7
                        score += (language.score - state.language.score) * strength
                        score -= crossedPause * Self.pauseCrossingCost
                        score += min(1, max(0, pauses[range.upperBound] ?? 0)) * 0.4
                        if options.learning { score += personal?.boost(code: String(chars.prefix(range.upperBound)), text: text) ?? 0 }
                        let segment = Segment(range: range, code: edge.entry.code, text: edge.entry.text, kind: edge.kind)
                        beams[range.upperBound].append(Path(candidate: path.appending(segment, score: score), language: language))
                }
                for edge in edges { for state in beams[start] { extend(edge, from: state) } }
                // A character that continues a word (厲 → 害) may be too rare to survive the
                // per-fragment cap; offer it whenever the keys can spell or abbreviate it.
                if intersecting.isEmpty {
                    let offered = Set(edges.map(\.entry.text))
                    for state in beams[start] {
                        let tail = String((contextTail + state.candidate.text).suffix(3))
                        let key = tail + "\u{1}" + fragment
                        let extra: [Edge]
                        if let cached = continuationCache[key] { extra = cached }
                        else {
                            extra = lexicon.wordContinuations(after: tail).compactMap { text in
                                offered.contains(text) ? nil : match(fragment, text: text, options: options)
                            }
                            continuationCache[key] = extra
                        }
                        for edge in extra { extend(edge, from: state) }
                    }
                }
                if beams[range.upperBound].count > width*8 {
                    let end = range.upperBound
                    beams[end] = end < chars.count ? keepingWordStarts(prune(beams[end]), from: beams[end], at: end) : prune(beams[end])
                }
            }
        }
        return pinningExactCode(prune(beams[chars.count]).map(\.candidate), code: code, raw: input, locks: locks, options: options)
    }
    /// 最簡碼 mode only: when all the keys typed so far spell one quick code (jw = 挺), that
    /// character comes first, ahead of abbreviation guesses such as 進 (jwn), however common.
    /// Limited to 1–2 keys: longer inputs are often two abbreviated characters.
    static let pinnedExactCodeLength = 2
    private func pinningExactCode(_ list: [Candidate], code: String, raw: String, locks: [Segment], options: EngineOptions) -> [Candidate] {
        guard options.shortestCodeOnly, locks.isEmpty, !raw.contains(" "), code.count <= Self.pinnedExactCodeLength else { return list }
        // The best-ranked code owner: table order, but a recommended code beats a penalized one.
        let exact = Array(lexicon.exact(code).enumerated().min { (lexicon.penalty($0.element), $0.offset) < (lexicon.penalty($1.element), $1.offset) }.map { [$0.element] } ?? [])
        guard !exact.isEmpty else { return list }
        let pinned = exact.map { Candidate(segments: [Segment(range: 0..<code.count, code: $0.code, text: $0.text, kind: .exact)], score: list.first?.score ?? 0) }
        let texts = Set(pinned.map(\.text))
        return pinned + list.filter { !texts.contains($0.text) }
    }
    public func alternatives(for segment: Segment, input: String, options: EngineOptions = .init()) -> [Segment] {
        let chars = Array(ParsedComposition(input).code)
        guard segment.range.lowerBound >= 0, segment.range.upperBound <= chars.count else { return [] }
        return matches(String(chars[segment.range]), prefix: options.prefixAbbreviation, firstLast: options.firstLastAbbreviation, fuzzy: true, touches: []).map {
            Segment(range: segment.range, code: $0.entry.code, text: $0.entry.text, kind: $0.kind)
        }
    }
    public static let neighbors: [Character: String] = [
        "q":"wa", "w":"qeas", "e":"wrsd", "r":"etdf", "t":"ryfg", "y":"tugh", "u":"yihj", "i":"uojk", "o":"ipkl", "p":"ol",
        "a":"qwsz", "s":"awedxz", "d":"serfcx", "f":"drtgvc", "g":"ftyhbv", "h":"gyujnb", "j":"huikmn", "k":"jiolm", "l":"kop",
        "z":"asx", "x":"zsdc", "c":"xdfv", "v":"cfgb", "b":"vghn", "n":"bhjm", "m":"njk"
    ]
}
