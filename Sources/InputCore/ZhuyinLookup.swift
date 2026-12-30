import Foundation

/// 注音反查: find characters by Zhuyin reading and show their input codes.
public struct ReverseLookupResult: Hashable {
    public let text: String
    public let reading: String
    public let codes: [String]
}

public final class ZhuyinLookup {
    public static let tones: Set<Character> = ["ˊ", "ˇ", "ˋ", "˙"]
    private struct Item { let text: String; let reading: String; let base: String; let frequency: Double }
    private let items: [Item] // Sorted by frequency, most common first.
    private let codes: [String: [String]]

    /// `entries` should be the codes the engine actually accepts, so the hint is always typeable.
    /// Include selection keys and rank by optional hints, then by length.
    public init(readings: [(text: String, reading: String)], frequencies: [String: Double], entries: [CodeEntry], kinds: [String: CodeKind] = [:]) {
        let typed = LexiconData.typedCodes(entries)
        func rank(_ kind: CodeKind?) -> Int {
            switch kind {
            case .recommended?, .recommendedFull?: return 0
            case .quick?: return 1
            case nil: return 2
            case .alternate?: return 3
            }
        }
        var best: [String: [String: (length: Int, rank: Int)]] = [:]
        for entry in entries where entry.text.count == 1 {
            let k = LexiconData.key(entry.code, entry.text)
            guard let t = typed[k] else { continue }
            let r = rank(kinds[k] ?? kinds[LexiconData.key(t.code, entry.text)])
            if let current = best[entry.text]?[t.code], (current.rank, current.length) <= (r, t.length) { continue }
            best[entry.text, default: [:]][t.code] = (t.length, r)
        }
        func group(_ r: Int) -> Int { r == 3 ? 2 : (r == 2 && !kinds.isEmpty ? 1 : 0) }
        var codes: [String: [String]] = [:]
        for (text, list) in best {
            codes[text] = list.sorted {
                let a = (group($0.value.rank), $0.value.length, $0.value.rank), b = (group($1.value.rank), $1.value.length, $1.value.rank)
                return a == b ? $0.key < $1.key : a < b
            }.map(\.key)
        }
        self.codes = codes
        items = readings.compactMap { pair in
            guard codes[pair.text] != nil else { return nil }
            return Item(text: pair.text, reading: pair.reading, base: Self.base(pair.reading), frequency: frequencies[pair.text] ?? 0)
        }.sorted { $0.frequency == $1.frequency ? $0.text < $1.text : $0.frequency > $1.frequency }
    }

    public var isEmpty: Bool { items.isEmpty }

    static func base(_ reading: String) -> String { String(reading.filter { !tones.contains($0) }) }

    /// - Parameters:
    ///   - input: Zhuyin typed so far, optionally ending in a tone mark.
    ///   - firstTone: the syllable was closed with space (一聲, no mark).
    /// With a tone, matches that exact reading; without one, every tone of the syllable,
    /// then readings that merely start with the input.
    public func lookup(_ input: String, firstTone: Bool = false, limit: Int = 60) -> [ReverseLookupResult] {
        guard !input.isEmpty else { return [] }
        var seen = Set<String>(), result: [ReverseLookupResult] = []
        func add(_ item: Item) {
            guard result.count < limit, seen.insert(item.text).inserted else { return }
            result.append(ReverseLookupResult(text: item.text, reading: item.reading, codes: Array(codes[item.text, default: []].prefix(3))))
        }
        if firstTone || Self.tones.contains(input.last!) {
            for item in items where item.reading == input { add(item) }
            return result
        }
        for item in items where item.base == input { add(item) }
        for item in items where item.base.hasPrefix(input) { add(item) }
        return result
    }
}
