import Foundation

/// Editable preedit. Spaces are boundaries, never text already sent to the host.
public struct Composition {
    private struct Key {
        var character: Character
        var touch: TouchHint
        var pause: Double?
    }
    private var keys: [Key] = []
    private var lastTime: TimeInterval?
    private var recentIntervals: [Double] = []
    public private(set) var cursor = 0 // Includes explicit separators.
    public private(set) var locks: [Segment] = []
    public init() {}
    public var raw: String { String(keys.map(\.character)) }
    public var code: String { String(keys.filter { $0.character != " " }.map(\.character)) }
    public var isEmpty: Bool { keys.isEmpty }
    public var count: Int { keys.count }
    public var touches: [TouchHint] { keys.filter { $0.character != " " }.map(\.touch) }
    public var pauseHints: [Int: Double] {
        var result: [Int: Double] = [:], position = 0
        for key in keys where key.character != " " {
            if let pause = key.pause, position > 0 { result[position] = pause }
            position += 1
        }
        return result
    }
    public var display: String {
        var text = ""
        for i in 0...keys.count {
            if i == cursor { text += "│" }
            guard i < keys.count else { continue }
            let key = keys[i]
            if key.pause != nil, i > 0, keys[i-1].character != " " { text += "┆" }
            text += key.character == " " ? " · " : String(key.character)
        }
        return text
    }
    /// Character offset in `display` of each cursor stop 0...count (the gap before key i).
    /// Lets the preview map a tap position back to a cursor position.
    public var displayStops: [Int] {
        var stops: [Int] = [], n = 0
        for i in 0...keys.count {
            stops.append(n)
            if i == cursor { n += 1 }
            guard i < keys.count else { continue }
            let key = keys[i]
            if key.pause != nil, i > 0, keys[i-1].character != " " { n += 1 }
            n += key.character == " " ? 3 : 1
        }
        return stops
    }
    public mutating func setCursor(_ index: Int) {
        cursor = min(keys.count, max(0, index)); lastTime = nil
    }
    public mutating func moveCursor(by delta: Int) {
        cursor = min(keys.count, max(0, cursor + delta)); lastTime = nil
    }
    /// For tapping a decoded segment or an explicit boundary control.
    public mutating func moveToCodeOffset(_ offset: Int) {
        var n = 0; cursor = keys.count
        for (i, key) in keys.enumerated() {
            if n == offset { cursor = i; break }
            if key.character != " " { n += 1 }
        }
        lastTime = nil
    }
    @discardableResult
    public mutating func insert(_ character: Character, at time: TimeInterval,
                                touch: TouchHint = .init(alternatives: [:]), pauseThreshold: Double? = 0.45) -> Bool {
        guard CINParser.alphabet.contains(character), code.count < InputEngine.maximumInputLength else { return false }
        let position = keys.prefix(cursor).filter { $0.character != " " }.count
        let appending = cursor == keys.count
        var pause: Double?
        if appending, keys.last?.character != " ", let lastTime, time >= lastTime {
            let interval = time-lastTime
            let sorted = recentIntervals.sorted()
            let cadence = sorted.isEmpty ? 0 : sorted[sorted.count/2]
            if let threshold = pauseThreshold {
                let effective = max(0.15, threshold, cadence*2.5)
                if interval >= effective { pause = min(1, interval/effective*0.6) }
            }
            if interval <= 2 { recentIntervals.append(interval); recentIntervals = Array(recentIntervals.suffix(8)) }
        }
        locks = locks.compactMap { s in
            if s.range.lowerBound < position && position < s.range.upperBound { return nil }
            if s.range.lowerBound >= position { return shifted(s, by: 1) }
            return s
        }
        if cursor < keys.count { keys[cursor].pause = nil }
        keys.insert(Key(character: character, touch: touch, pause: pause), at: cursor)
        cursor += 1; lastTime = appending ? time : nil
        return true
    }
    @discardableResult
    public mutating func insertBoundary() -> Bool {
        lastTime = nil
        guard cursor > 0, keys[cursor-1].character != " ",
              cursor == keys.count || keys[cursor].character != " " else { return false }
        let position = keys.prefix(cursor).filter { $0.character != " " }.count
        locks.removeAll { $0.range.lowerBound < position && position < $0.range.upperBound }
        // An explicit delimiter supersedes timing guesses in the chunk just closed.
        var previous = cursor-1
        while previous >= 0, keys[previous].character != " " {
            keys[previous].pause = nil; previous -= 1
        }
        if cursor < keys.count { keys[cursor].pause = nil }
        keys.insert(Key(character: " ", touch: .init(alternatives: [:]), pause: nil), at: cursor)
        cursor += 1
        return true
    }
    /// Backspace removes an explicit boundary before removing the preceding letter.
    @discardableResult
    public mutating func deleteBackward() -> Bool {
        lastTime = nil
        guard cursor > 0 else { return false }
        let removed = keys[cursor-1]
        if removed.character != " " {
            let position = keys.prefix(cursor-1).filter { $0.character != " " }.count
            locks = locks.compactMap { s in
                if s.range.contains(position) { return nil }
                if s.range.lowerBound > position { return shifted(s, by: -1) }
                return s
            }
        }
        keys.remove(at: cursor-1); cursor -= 1
        if cursor < keys.count { keys[cursor].pause = nil }
        // Editing can leave adjacent separators. Collapse them, preserving the caret.
        if cursor > 0, cursor < keys.count, keys[cursor-1].character == " ", keys[cursor].character == " " { keys.remove(at: cursor) }
        if keys.first?.character == " " { keys.removeFirst(); cursor = max(0, cursor-1) }
        return true
    }
    /// Letters before the caret (separators not counted).
    public var codeCursor: Int { keys.prefix(cursor).filter { $0.character != " " }.count }
    /// Splits at a code offset with a manual separator; the caret stays between the same letters.
    @discardableResult
    public mutating func split(atCodeOffset offset: Int) -> Bool {
        guard offset > 0, offset < code.count else { return false }
        let saved = cursor
        moveToCodeOffset(offset)
        let at = cursor
        guard insertBoundary() else { cursor = saved; return false }
        cursor = saved > at ? saved + 1 : saved
        return true
    }
    /// Merges across a code offset: drops a manual separator or pause hint sitting there.
    public mutating func join(atCodeOffset offset: Int) {
        var n = 0, i = 0
        while i < keys.count {
            if keys[i].character == " " {
                if n == offset { keys.remove(at: i); if cursor > i { cursor -= 1 }; continue }
            } else {
                if n == offset { keys[i].pause = nil }
                n += 1
            }
            i += 1
        }
        lastTime = nil
    }
    public mutating func lock(_ segment: Segment) {
        guard segment.range.lowerBound >= 0, segment.range.upperBound <= code.count else { return }
        locks.removeAll { $0.range.overlaps(segment.range) }; locks.append(segment)
    }
    public mutating func unlockAll() { locks = [] }
    public mutating func unlock(_ range: Range<Int>) { locks.removeAll { $0.range.overlaps(range) } }
    public mutating func resetTiming() { lastTime = nil }
    public mutating func clear() { self = Composition() }
    private func shifted(_ segment: Segment, by n: Int) -> Segment {
        Segment(range: (segment.range.lowerBound+n)..<(segment.range.upperBound+n), code: segment.code, text: segment.text, kind: segment.kind)
    }
}

struct ParsedComposition {
    let code: String
    let boundaries: Set<Int>
    init(_ raw: String) {
        var letters = "", stops = Set<Int>()
        for character in raw.lowercased() {
            if character == " " { if !letters.isEmpty { stops.insert(letters.count) } }
            else { letters.append(character) }
        }
        code = letters; boundaries = stops
    }
}
