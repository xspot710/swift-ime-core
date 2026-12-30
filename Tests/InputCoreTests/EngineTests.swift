import XCTest
@testable import InputCore
final class EngineTests: XCTestCase {
    func engine() -> InputEngine {
        InputEngine(lexicon: Lexicon(LexiconData(entries: [.init("ab","你"), .init("cd","好"), .init("jk","甲"), .init("jl","乙"), .init("abcd","妳"), .init("efg","天"), .init("hijk","氣")], frequencies: ["你好":10000,"天氣":8000,"你":100,"好":100,"甲":2,"乙":1000])))
    }
    func testCINSectionsAndOrder() throws {
        let cin = "\u{feff}%keyname begin\na A\n%keyname end\n%chardef begin\nab 你\nab 妳\nab 你\n%chardef end"
        XCTAssertEqual(try CINParser.parse(cin), [.init("ab","你"),.init("ab","妳")])
        XCTAssertThrowsError(try CINParser.parse("%chardef begin\nab 你"))
        XCTAssertThrowsError(try CINParser.parse("%chardef begin\n123 你\n%chardef end"))
    }
    func testTraditionalPreservesTable() {
        var o = EngineOptions(); o.mode = .traditional
        XCTAssertEqual(engine().candidates(for:"abcd",options:o).map(\.text),["妳"])
    }
    func testContinuousAndMixedLengths() {
        XCTAssertEqual(engine().candidates(for:"abcd").first?.text,"你好")
        XCTAssertEqual(engine().candidates(for:"efghij").first?.text,"天氣")
    }
    func testCorrectionsAndExactPriority() {
        let e = engine()
        XCTAssertTrue(e.candidates(for:"jj").contains { $0.text == "甲" && $0.corrected })
        XCTAssertTrue(e.candidates(for:"jkk").contains { $0.text == "甲" && $0.corrected })
        XCTAssertTrue(e.candidates(for:"ef").contains { $0.text == "天" })
        XCTAssertEqual(e.candidates(for:"jk").first?.text,"甲")
        var o = EngineOptions(); o.fuzzy = false
        XCTAssertFalse(e.candidates(for:"jj",options:o).contains { $0.corrected })
    }
    func testLocksPreserveOtherSegments() {
        let lock=Segment(range:0..<2,code:"abcd",text:"妳",kind:.reduced)
        XCTAssertEqual(engine().candidates(for:"abcd",locks:[lock]).first?.text,"妳好")
    }
    func testPredictionAndBounds() {
        XCTAssertEqual(engine().lexicon.predictions(after:"你好你").first,"好")
        XCTAssertTrue(engine().candidates(for:String(repeating:"a",count:65)).isEmpty)
        XCTAssertTrue(engine().candidates(for:"").isEmpty)
        XCTAssertTrue(engine().candidates(for:"你").isEmpty)
    }
    func testSQLitePersonalPersistenceAndClear() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        do { let store=try PersonalStore(path:url.path); try store.learn(code:"ab'",text:"你"); XCTAssertGreaterThan(store.boost(code:"ab'",text:"你"),0) }
        let store=try PersonalStore(path:url.path); XCTAssertGreaterThan(store.boost(code:"ab'",text:"你"),0)
        try store.clear(); XCTAssertEqual(store.boost(code:"ab'",text:"你"),0)
    }
    func testDatabaseAtomicReplacement() throws {
        let url=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:url) }
        try LexiconDatabase.write(engine().lexicon.data,to:url)
        XCTAssertEqual(try LexiconDatabase.read(url).entries,engine().lexicon.data.entries)
        try LexiconDatabase.write(LexiconData(entries:[.init("a","新")]),to:url)
        XCTAssertEqual(try LexiconDatabase.read(url).entries,[.init("a","新")])
    }
    func testFrequencyValidation() throws {
        XCTAssertEqual(try CINParser.frequencies("你好\t30")["你好"],30)
        XCTAssertThrowsError(try CINParser.frequencies("你\tnan"))
        XCTAssertThrowsError(try CINParser.frequencies("你\t-1"))
    }
    func testMissingInteriorCode() {
        var o = EngineOptions(); o.firstLastAbbreviation = false
        XCTAssertTrue(engine().candidates(for: "eg", options: o).contains { $0.text == "天" && $0.corrected })
    }
    func testAbbreviationToggles() {
        let e = engine()
        var o = EngineOptions(); o.fuzzy = false
        // Defaults: prefix (ef → efg) and first+last (eg → efg, hk → hijk) both on.
        XCTAssertTrue(e.candidates(for: "ef", options: o).contains { $0.text == "天" && $0.reduced })
        XCTAssertTrue(e.candidates(for: "eg", options: o).contains { $0.text == "天" && $0.reduced })
        XCTAssertEqual(e.candidates(for: "eghk", options: o).first?.text, "天氣")
        o.firstLastAbbreviation = false
        XCTAssertTrue(e.candidates(for: "ef", options: o).contains { $0.text == "天" })
        XCTAssertFalse(e.candidates(for: "eg", options: o).contains { $0.text == "天" })
        o.firstLastAbbreviation = true; o.prefixAbbreviation = false
        XCTAssertFalse(e.candidates(for: "ef", options: o).contains { $0.text == "天" })
        XCTAssertTrue(e.candidates(for: "eg", options: o).contains { $0.text == "天" })
        o.firstLastAbbreviation = false
        XCTAssertTrue(e.candidates(for: "ef", options: o).isEmpty)
        XCTAssertTrue(e.candidates(for: "eg", options: o).isEmpty)
        XCTAssertEqual(e.candidates(for: "efghijk", options: o).first?.text, "天氣")
        XCTAssertEqual(e.candidates(for: "ab", options: o).first?.text, "你") // table codes still exact
        let seg = Segment(range: 0..<2, code: "efg", text: "天", kind: .reduced)
        XCTAssertFalse(e.alternatives(for: seg, input: "eg", options: o).contains { $0.kind == .reduced })
    }
    func testShortestCodesOnly() {
        // Table order matters: 的 is first under d; 前 and 也 are only later candidates there.
        let data = LexiconData(entries: [.init("al","也"), .init("al","龍"), .init("alv","龍"), .init("beur","前"), .init("bi","前"),
                                         .init("d","的"), .init("pdna","的"), .init("dur","前"), .init("d","也"), .init("d","前"),
                                         .init("hwn","道"), .init("dmw","道"), .init("btmw","道"), .init("x","乙"), .init("x","甲")])
        let short = data.shortestCodesOnly().entries
        XCTAssertEqual(Set(short), [.init("al","也"), .init("alv","龍"), .init("bi","前"), .init("d","的"),
                                     .init("hwn","道"), .init("dmw","道"), .init("x","乙"), .init("x","甲")])
    }
    func testZhuyinLookup() {
        let z = ZhuyinLookup(readings: [("走","ㄗㄡˇ"), ("鄒","ㄗㄡ"), ("奏","ㄗㄡˋ"), ("左","ㄗㄨㄛˇ"), ("無","ㄗㄡˇ")],
                             frequencies: ["走": 100, "鄒": 10, "奏": 50, "左": 80],
                             entries: [.init("yzn","走"), .init("yz","走"), .init("xx","鄒"), .init("zz","奏"), .init("aa","左")])
        XCTAssertEqual(z.lookup("ㄗㄡˇ").map(\.text), ["走"]) // 無 has no code, so it is skipped.
        XCTAssertEqual(z.lookup("ㄗㄡˇ").first?.codes, ["yz", "yzn"])
        XCTAssertEqual(z.lookup("ㄗㄡ", firstTone: true).map(\.text), ["鄒"])
        XCTAssertEqual(z.lookup("ㄗㄡ").map(\.text), ["走", "奏", "鄒"])
        XCTAssertEqual(z.lookup("ㄗ").map(\.text), ["走", "左", "奏", "鄒"])
        XCTAssertTrue(z.lookup("").isEmpty)
    }
    func testSimplifiedOutput() {
        XCTAssertEqual(ScriptConversion.simplified("嘸蝦米輸入法，於是頭髮變長了"), "呒虾米输入法，于是头发变长了")
        XCTAssertEqual(ScriptConversion.simplified("abc 123 「」"), "abc 123 「」")
    }
    func testOptionsDecodeOldSettings() throws {
        let o = try JSONDecoder().decode(EngineOptions.self, from: Data(#"{"mode":"smart"}"#.utf8))
        XCTAssertTrue(o.prefixAbbreviation && o.firstLastAbbreviation)
    }
    func testCancelledSearchStops() {
        let token = QueryCancellation(); token.cancel()
        XCTAssertTrue(engine().candidates(for: "abcd", cancellation: token).isEmpty)
    }
    func testContextChangesRanking() {
        let e = InputEngine(lexicon: Lexicon(LexiconData(entries: [.init("ab", "好"), .init("ab", "們")], frequencies: ["你好": 10000, "我們": 10000])))
        XCTAssertEqual(e.candidates(for: "ab", context: "你").first?.text, "好")
        XCTAssertEqual(e.candidates(for: "ab", context: "我").first?.text, "們")
    }
    func testTouchHintAndLearning() throws {
        let store = try PersonalStore(path: ":memory:")
        let e = InputEngine(lexicon: Lexicon(LexiconData(entries: [.init("jk", "甲"), .init("jl", "乙")], frequencies: ["甲": 100, "乙": 100])), personal: store)
        let plain = e.candidates(for: "jj").first { $0.text == "甲" }!.score
        let touched = e.candidates(for: "jj", touches: [.init(alternatives: [:]), .init(alternatives: ["k":1])]).first { $0.text == "甲" }!.score
        XCTAssertGreaterThan(touched, plain)
        for _ in 0..<10 { try store.learn(code: "jj", text: "乙") }
        var o = EngineOptions(); o.learning = true
        XCTAssertEqual(e.candidates(for: "jj", options: o).first?.text,"乙")
    }
}
