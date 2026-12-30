import InputCore

// A deliberately ambiguous toy lexicon: the whole string is also a single code.
let data = LexiconData(
    entries: [CodeEntry("ab", "你"), CodeEntry("cd", "好"), CodeEntry("abcd", "妳"),
              CodeEntry("ef", "天"), CodeEntry("gh", "氣")],
    frequencies: ["你好": 10_000, "天氣": 8_000, "你": 100, "好": 100]
)
let engine = InputEngine(lexicon: Lexicon(data))
let input = CommandLine.arguments.dropFirst().first ?? "abcd"

for mode in [InputMode.smart, .traditional] {
    var options = EngineOptions()
    options.mode = mode
    let results = engine.candidates(for: input, options: options)
    print("\(mode) / \(input)")
    if results.isEmpty { print("  No candidate in the toy lexicon.") }
    for candidate in results.prefix(5) {
        let path = candidate.segments.map(\.code).joined(separator: " + ")
        print("  \(candidate.text)  [\(path)]")
    }
}
