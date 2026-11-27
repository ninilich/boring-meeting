import XCTest
@testable import BoringMeeting

final class MeetingTitleTests: XCTestCase {
    private func n(_ s: String) -> String? { MeetingTitle.normalized(s) }

    func testMaxLengthConstant() { XCTAssertEqual(MeetingTitle.maxLength, 200) }

    // MARK: rejection
    func testEmptyRejected() { XCTAssertNil(n("")) }
    func testSpacesOnlyRejected() { XCTAssertNil(n("     ")) }
    func testNewlineOnlyRejected() {
        XCTAssertNil(n("\n"))
        XCTAssertNil(n("\r\n"))
        XCTAssertNil(n("\n\n\r\r"))
    }
    func testTabsOnlyRejected() { XCTAssertNil(n("\t\t")) }
    func testLineSeparatorsOnlyRejected() {
        XCTAssertNil(n("\u{2028}"))
        XCTAssertNil(n("\u{2029}\u{2028}"))
    }
    func testMixedWhitespaceOnlyRejected() { XCTAssertNil(n(" \t\n\r\u{2028}\u{2029} ")) }

    // MARK: trimming
    func testTrimsLeadingAndTrailingSpaces() { XCTAssertEqual(n("  Standup  "), "Standup") }
    func testTrimsLeadingTrailingNewlinesAndTabs() { XCTAssertEqual(n("\n\tStandup\t\n"), "Standup") }
    func testPlainTitleUnchanged() { XCTAssertEqual(n("Weekly sync"), "Weekly sync") }
    func testDoesNotCollapseInnerSpaces() { XCTAssertEqual(n("a    b"), "a    b") }
    func testDoesNotAlterCase() { XCTAssertEqual(n("  mIxEd CASE  "), "mIxEd CASE") }

    // MARK: newline-like replacement
    func testInnerNewlineBecomesSpace() { XCTAssertEqual(n("a\nb"), "a b") }
    func testInnerCRBecomesSpace() { XCTAssertEqual(n("a\rb"), "a b") }
    func testInnerTabBecomesSpace() { XCTAssertEqual(n("a\tb"), "a b") }
    func testInnerLineSeparatorBecomesSpace() { XCTAssertEqual(n("a\u{2028}b"), "a b") }
    func testInnerParagraphSeparatorBecomesSpace() { XCTAssertEqual(n("a\u{2029}b"), "a b") }
    func testResultNeverContainsNewlineLikeCharacters() {
        let r = n("x\ny\rz\tw\u{2028}v\u{2029}u")!
        for bad in ["\n", "\r", "\t", "\u{2028}", "\u{2029}"] {
            XCTAssertFalse(r.contains(bad), "contains \(bad.unicodeScalars.first!.value)")
        }
        XCTAssertEqual(r, "x y z w v u")
    }

    // MARK: length
    func testExactly200Kept() {
        let s = String(repeating: "a", count: 200)
        XCTAssertEqual(n(s), s)
    }
    func testTruncatesTo200Characters() {
        let r = n(String(repeating: "a", count: 201))
        XCTAssertEqual(r, String(repeating: "a", count: 200))
        XCTAssertEqual(n(String(repeating: "b", count: 5000))?.count, 200)
    }
    func testTruncationThenTrimsAgain() {
        // 199 'a' + 3 spaces + 'b': cut at 200 leaves trailing space, which must be trimmed.
        let s = String(repeating: "a", count: 199) + "   b"
        XCTAssertEqual(n(s), String(repeating: "a", count: 199))
    }
    func testLeadingWhitespaceDoesNotCountTowardLimit() {
        let core = String(repeating: "a", count: 200)
        XCTAssertEqual(n("   " + core), core)
    }
    func testLongWhitespaceThenTextTruncatesAfterTrim() {
        XCTAssertEqual(n(String(repeating: " ", count: 500) + "ok"), "ok")
    }
    func testLongAllWhitespaceRejected() { XCTAssertNil(n(String(repeating: " ", count: 1000))) }

    // MARK: unicode
    func testDiacriticsPreserved() { XCTAssertEqual(n("  Café Résumé  "), "Café Résumé") }
    func testNFDStaysNotAltered() {
        let nfd = "Cafe\u{301}"
        XCTAssertEqual(n(nfd), nfd)
    }
    func testCyrillicAndCJK() {
        // Cyrillic fixture for Unicode trimming}
        XCTAssertEqual(n(" Встреча команды "), "Встреча команды")
        XCTAssertEqual(n("会议记录"), "会议记录")
    }
    func testEmojiNotSplit() {
        let emoji = "👨‍👩‍👧‍👦" // single Character, many scalars
        let s = String(repeating: "a", count: 199) + emoji + "zzz"
        let r = n(s)!
        XCTAssertEqual(r.count, 200)
        XCTAssertTrue(r.hasSuffix(emoji))
        XCTAssertEqual(r, String(repeating: "a", count: 199) + emoji)
    }
    func testCombiningMarkNotSplit() {
        let e = "e\u{301}"
        let s = String(repeating: e, count: 201)
        let r = n(s)!
        XCTAssertEqual(r.count, 200)
        XCTAssertEqual(r, String(repeating: e, count: 200))
    }
    func testSkinToneEmojiAtBoundary() {
        let e = "👍🏽"
        let r = n(String(repeating: e, count: 250))!
        XCTAssertEqual(r.count, 200)
        XCTAssertEqual(r, String(repeating: e, count: 200))
    }
    func testEmojiOnlyTitleAccepted() { XCTAssertEqual(n("🎙️"), "🎙️") }
    func testNonBreakingSpaceIsWhitespaceTrimmed() { XCTAssertEqual(n("\u{00A0}x\u{00A0}"), "x") }

    // MARK: idempotency and consistency
    func testIdempotentOnTable() {
        let inputs = ["  a  ", "a\nb", "\tx\t", "a\u{2028}b  ", String(repeating: "a", count: 199) + "   b",
                      String(repeating: "é", count: 300), "👨‍👩‍👧‍👦 team", "x    y", "plain"]
        for i in inputs {
            let once = n(i)
            XCTAssertNotNil(once, i)
            XCTAssertEqual(n(once!), once, "not idempotent for \(i.debugDescription)")
        }
    }
    func testRepeatedCallsSameResult() {
        let s = "  a\nb  "
        let first = n(s)
        for _ in 0..<50 { XCTAssertEqual(n(s), first) }
    }
    func testNilIsStableForRejected() {
        for _ in 0..<3 { XCTAssertNil(n(" \n ")) }
    }
    func testResultNeverExceedsMaxAndHasNoEdgeWhitespace() {
        let inputs = ["", " ", "a", " a ", String(repeating: "ab ", count: 200), "\n" + String(repeating: "x", count: 250) + "\n",
                      String(repeating: "a", count: 199) + "\t\tb"]
        for i in inputs {
            guard let r = n(i) else { continue }
            XCTAssertLessThanOrEqual(r.count, MeetingTitle.maxLength)
            XCTAssertEqual(r, r.trimmingCharacters(in: .whitespacesAndNewlines))
            XCTAssertFalse(r.isEmpty)
        }
    }
    /// CLI and UI both call the same function: a newline-only title must be rejected (old router accepted it).
    func testNewlineOnlyIsNotAcceptedLikeOldRouter() {
        XCTAssertNil(n("\n"))
        XCTAssertNil(n(" \n "))
    }
    /// Adversarial: very large input must not crash or hang.
    func testHugeInput() {
        let r = n(String(repeating: "ab\n", count: 100_000))
        XCTAssertEqual(r?.count, 200)
    }
    func testNullAndOtherControlCharsDoNotCrash() {
        _ = n("a\u{0}b")
        _ = n("\u{7}\u{1B}[31mred")
        _ = n("\u{202E}rtl")
    }
}
