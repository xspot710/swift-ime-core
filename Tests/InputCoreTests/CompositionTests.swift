import XCTest
@testable import InputCore

final class CompositionTests: XCTestCase {
    func testPauseHintsAndManualBoundaries() {
        var c = Composition()
        c.insert("a", at: 1); c.insert("y", at: 1.1)
        c.insert("e", at: 1.8); c.insert("d", at: 1.9)
        XCTAssertEqual(c.pauseHints.keys.sorted(), [2])
        c.insertBoundary(); c.insertBoundary() // Idempotent, never commit on repeated space.
        XCTAssertTrue(c.pauseHints.isEmpty) // Manual delimiter supersedes timing inside the chunk.
        c.insert("k", at: 8)
        XCTAssertEqual(c.raw, "ayed k")
        XCTAssertEqual(c.touches.count, 5)
        XCTAssertEqual(ParsedComposition(c.raw).boundaries, [4])
        XCTAssertNil(c.pauseHints[4])
    }
    func testJoinRemovesBoundaryAndPause() {
        var c = Composition()
        c.insert("a", at: 1); c.insert("b", at: 1.1); c.insert("c", at: 5); c.insert("d", at: 5.1) // Pause before c.
        XCTAssertEqual(c.pauseHints.keys.sorted(), [2])
        c.join(atCodeOffset: 2)
        XCTAssertTrue(c.pauseHints.isEmpty); XCTAssertEqual(c.raw, "abcd")
        c.moveCursor(by: -2); c.insertBoundary()
        XCTAssertEqual(c.raw, "ab cd")
        c.join(atCodeOffset: 2)
        XCTAssertEqual(c.raw, "abcd"); XCTAssertEqual(c.cursor, 2)
    }
    func testSplitAddsBoundaryAndKeepsCaret() {
        var c = Composition()
        for (i, ch) in "edkmhn".enumerated() { c.insert(ch, at: Double(i) * 0.1) }
        XCTAssertTrue(c.split(atCodeOffset: 2))
        XCTAssertEqual(c.raw, "ed kmhn"); XCTAssertEqual(c.cursor, 7); XCTAssertEqual(c.codeCursor, 6)
        XCTAssertFalse(c.split(atCodeOffset: 2)) // Already split there.
        XCTAssertFalse(c.split(atCodeOffset: 0)); XCTAssertFalse(c.split(atCodeOffset: 6))
        c.moveCursor(by: -6) // Caret between e and d.
        XCTAssertTrue(c.split(atCodeOffset: 4))
        XCTAssertEqual(c.raw, "ed km hn"); XCTAssertEqual(c.cursor, 1)
        XCTAssertTrue(c.split(atCodeOffset: 1))
        XCTAssertEqual(c.raw, "e d km hn"); XCTAssertEqual(c.cursor, 1) // Caret was right at the cut: stays left of it.
    }
    func testEditInMiddleAndDeleteBoundary() {
        var c = Composition()
        for (i, ch) in "ay ed km".enumerated() {
            if ch == " " { c.insertBoundary() } else { c.insert(ch, at: Double(i)*0.1) }
        }
        c.moveCursor(by: -3) // ay ed| km
        XCTAssertEqual(c.cursor, 5)
        c.insert("n", at: 9)
        XCTAssertEqual(c.raw, "ay edn km")
        XCTAssertEqual(c.code, "ayednkm")
        XCTAssertTrue(c.pauseHints.isEmpty) // Editing time is not typing cadence.
        c.moveCursor(by: 1); c.deleteBackward()
        XCTAssertEqual(c.raw, "ay ednkm")
        XCTAssertEqual(c.cursor, 6)
        c.insertBoundary()
        XCTAssertEqual(c.raw, "ay edn km")
        c.moveCursor(by: -100); XCTAssertFalse(c.deleteBackward())
        c.moveCursor(by: 100); XCTAssertEqual(c.cursor, c.count)
    }
    func testLocksShiftAndInvalidateOnlyEditedSegment() {
        var c = Composition()
        for (i, ch) in "abcd".enumerated() { c.insert(ch, at: Double(i)*0.1) }
        c.lock(Segment(range: 0..<2, code: "ab", text: "你", kind: .exact))
        c.lock(Segment(range: 2..<4, code: "cd", text: "好", kind: .exact))
        c.moveCursor(by: -3); c.insert("z", at: 9)
        XCTAssertEqual(c.locks.map(\.text), ["好"])
        XCTAssertEqual(c.locks.first?.range, 3..<5)
        c.deleteBackward()
        XCTAssertEqual(c.locks.first?.range, 2..<4)
        c.moveToCodeOffset(3); c.insertBoundary()
        XCTAssertTrue(c.locks.isEmpty)
    }
    func testExplicitBoundaryAndPauseHaveDifferentStrength() {
        let e = InputEngine(lexicon: Lexicon(LexiconData(entries: [.init("ab", "甲"), .init("cd", "乙"), .init("abcd", "丙")], frequencies: ["甲":1, "乙":1, "丙":10000])))
        XCTAssertEqual(e.candidates(for: "abcd").first?.text, "丙")
        let paused = e.candidates(for: "abcd", pauseHints: [2:1])
        XCTAssertTrue(paused.contains { $0.text == "丙" }) // A pause never forbids the full code.
        XCTAssertLessThan(paused.first { $0.text == "丙" }!.score, e.candidates(for: "abcd").first!.score)
        let spaced = e.candidates(for: "ab cd")
        XCTAssertFalse(spaced.contains { $0.text == "丙" })
        XCTAssertTrue(spaced.allSatisfy { c in c.segments.allSatisfy { !($0.range.lowerBound < 2 && $0.range.upperBound > 2) } })
        var options = EngineOptions(); options.pauseSegmentation = false
        XCTAssertEqual(e.candidates(for: "abcd", options: options), e.candidates(for: "abcd", options: options, pauseHints: [2:1]))
    }
    func testLegacyOptionsStillDecode() throws {
        let data = Data(#"{"mode":"smart","fuzzy":true,"predictionStrength":0.6,"learning":true,"beamWidth":24}"#.utf8)
        let o = try JSONDecoder().decode(EngineOptions.self, from: data)
        XCTAssertTrue(o.learning); XCTAssertTrue(o.pauseSegmentation); XCTAssertEqual(o.pauseThreshold, 0.45)
    }
    func testConsistentlySlowTypingIsNotRepeatedlySplit() {
        var c = Composition()
        for (i, ch) in "abcdefgh".enumerated() { c.insert(ch, at: Double(i)*0.7) }
        XCTAssertLessThanOrEqual(c.pauseHints.count, 1)
        c.insert("j", at: 8)
        XCTAssertNotNil(c.pauseHints[8]) // A pause relative to the slow cadence still matters.
    }
    func testCompletingALockedCharacterPreservesOtherLocks() {
        var c = Composition()
        for (i, ch) in "edgz".enumerated() { c.insert(ch, at: Double(i)*0.1) }
        c.lock(Segment(range: 0..<2, code: "edn", text: "天", kind: .reduced))
        c.lock(Segment(range: 2..<4, code: "gz", text: "好", kind: .exact))
        c.unlock(0..<2); c.moveToCodeOffset(2); c.insert("n", at: 10)
        XCTAssertEqual(c.code, "edngz")
        XCTAssertEqual(c.locks.map(\.text), ["好"])
        XCTAssertEqual(c.locks.first?.range, 3..<5)
    }
    func testPauseCanFavorAWordBoundaryWithoutForcingIt() {
        let e = InputEngine(lexicon: Lexicon(LexiconData(entries: [.init("a", "甲"), .init("b", "乙"), .init("ab", "丙")], frequencies: ["甲乙":1000, "丙":1000])))
        XCTAssertEqual(e.candidates(for: "ab").first?.text, "丙")
        XCTAssertEqual(e.candidates(for: "ab", pauseHints: [1:1]).first?.text, "甲乙")
    }
    func testDisplayStopsMatchDisplay() {
        var c = Composition()
        for (i, ch) in "ab".enumerated() { c.insert(ch, at: Double(i) * 0.1) }
        c.insertBoundary()
        c.insert("c", at: 5) // long pause → no ┆ after a boundary
        c.insert("d", at: 9) // long pause → ┆ before d
        XCTAssertEqual(c.display, "ab · c┆d│")
        XCTAssertEqual(c.displayStops, [0, 1, 2, 5, 6, 8])
        c.setCursor(1)
        XCTAssertEqual(c.display, "a│b · c┆d")
        for (index, offset) in c.displayStops.enumerated() where index == c.cursor { XCTAssertEqual(Array(c.display)[offset], "│") }
        c.setCursor(99); XCTAssertEqual(c.cursor, c.count)
    }
}
