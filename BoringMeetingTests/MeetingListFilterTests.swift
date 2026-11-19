import XCTest
import SwiftData
@testable import BoringMeeting

final class MeetingListFilterTests: XCTestCase {

    // MARK: normalizedQuery
    func testNormalizedQueryEmptyIsNil() { XCTAssertNil(MeetingListFilter.normalizedQuery("")) }
    func testNormalizedQueryWhitespaceIsNil() {
        XCTAssertNil(MeetingListFilter.normalizedQuery("   "))
        XCTAssertNil(MeetingListFilter.normalizedQuery(" \t\n "))
    }
    func testNormalizedQueryTrims() {
        XCTAssertEqual(MeetingListFilter.normalizedQuery("  abc \n"), "abc")
    }
    func testNormalizedQueryKeepsInnerSpaceAndCase() {
        XCTAssertEqual(MeetingListFilter.normalizedQuery(" Foo  Bar "), "Foo  Bar")
    }
    func testNormalizedQueryIdempotent() {
        let once = MeetingListFilter.normalizedQuery("  x y ")
        XCTAssertEqual(MeetingListFilter.normalizedQuery(once ?? ""), once)
    }

    // MARK: matches
    private func m(_ t: String, _ tr: String, _ q: String) -> Bool {
        MeetingListFilter.matches(title: t, transcript: tr, query: q)
    }

    func testTitleHit() { XCTAssertTrue(m("Weekly sync", "", "sync")) }
    func testTranscriptHit() { XCTAssertTrue(m("Untitled", "we discussed budget", "budget")) }
    func testNoMatch() { XCTAssertFalse(m("Weekly sync", "hello", "zebra")) }
    func testCaseInsensitive() {
        XCTAssertTrue(m("Weekly SYNC", "", "sync"))
        XCTAssertTrue(m("x", "Budget", "BUDGET"))
    }
    func testDiacriticInsensitive() {
        XCTAssertTrue(m("Café meeting", "", "cafe"))
        XCTAssertTrue(m("Cafe", "", "café"))
        XCTAssertTrue(m("x", "résumé review", "resume"))
    }
    func testDecomposedVsPrecomposed() {
        XCTAssertTrue(m("Caf\u{65}\u{301}", "", "caf\u{E9}"))
    }
    func testEmptyTitleAndTranscript() { XCTAssertFalse(m("", "", "a")) }
    func testMultiWordPhrase() {
        XCTAssertTrue(m("Weekly team sync", "", "team sync"))
    }
    func testMultiWordAcrossTitleAndTranscriptIsNotRequired() {
        // Spec: match on title, then transcript (each separately). A phrase split across them must not match.
        XCTAssertFalse(m("alpha", "beta", "alpha beta"))
    }
    func testSpecialCharactersLiteral() {
        XCTAssertTrue(m("Q&A (draft) [v2]", "", "(draft)"))
        XCTAssertTrue(m("cost $5.00", "", "$5.00"))
        XCTAssertFalse(m("cost 5x00", "", "5.00"))
        XCTAssertTrue(m("a*b", "", "*"))
        XCTAssertTrue(m("path\\to", "", "\\"))
    }
    func testEmojiQuery() { XCTAssertTrue(m("Party 🎉", "", "🎉")) }

    // MARK: prunedSelection
    func testPruneRemovesHidden() {
        let a = UUID(), b = UUID(), c = UUID()
        XCTAssertEqual(MeetingListFilter.prunedSelection(selection: [a, b, c], visibleIDs: [a]), [a])
    }
    func testPruneEmptyVisibleClears() {
        XCTAssertEqual(MeetingListFilter.prunedSelection(selection: [UUID(), UUID()], visibleIDs: []), [])
    }
    func testPruneAllVisibleUnchanged() {
        let a = UUID(), b = UUID()
        XCTAssertEqual(MeetingListFilter.prunedSelection(selection: [a, b], visibleIDs: [a, b, UUID()]), [a, b])
    }
    func testPruneDoesNotAddVisibleUnselected() {
        let a = UUID(), b = UUID()
        XCTAssertEqual(MeetingListFilter.prunedSelection(selection: [a], visibleIDs: [a, b]), [a])
    }
    func testPruneEmptySelection() {
        XCTAssertEqual(MeetingListFilter.prunedSelection(selection: [], visibleIDs: [UUID()]), [])
    }
    func testPruneIdempotent() {
        let a = UUID(), b = UUID()
        let once = MeetingListFilter.prunedSelection(selection: [a, b], visibleIDs: [a])
        XCTAssertEqual(MeetingListFilter.prunedSelection(selection: once, visibleIDs: [a]), once)
    }
}

final class MeetingDayGroupingTests: XCTestCase {
    private func cal(_ tz: String) -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: tz)!
        c.locale = Locale(identifier: "en_US")
        return c
    }
    private func date(_ c: Calendar, _ y: Int, _ mo: Int, _ d: Int, _ h: Int = 0, _ mi: Int = 0, _ s: Int = 0) -> Date {
        c.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }
    private func group(_ items: [(id: UUID, date: Date)], _ c: Calendar, _ now: Date) -> [MeetingDayGroup] {
        MeetingDayGrouping.group(items, calendar: c, now: now)
    }

    func testEmptyInput() {
        let c = cal("UTC")
        XCTAssertEqual(group([], c, date(c, 2026, 5, 10)), [])
    }

    func testSingleItem() {
        let c = cal("UTC"); let id = UUID()
        let g = group([(id, date(c, 2026, 5, 10, 9))], c, date(c, 2026, 5, 10, 12))
        XCTAssertEqual(g.count, 1)
        XCTAssertEqual(g[0].ids, [id])
        XCTAssertTrue(c.isDate(g[0].day, inSameDayAs: date(c, 2026, 5, 10)))
    }

    func testSameDayKeepsInputOrder() {
        let c = cal("UTC"); let a = UUID(), b = UUID(), d = UUID()
        // Input deliberately not time-sorted: order within group must be input order.
        let items = [(a, date(c, 2026, 5, 10, 9)), (b, date(c, 2026, 5, 10, 18)), (d, date(c, 2026, 5, 10, 1))]
        let g = group(items.map { (id: $0.0, date: $0.1) }, c, date(c, 2026, 5, 10, 20))
        XCTAssertEqual(g.count, 1)
        XCTAssertEqual(g[0].ids, [a, b, d])
    }

    func testNewestDayFirst() {
        let c = cal("UTC"); let t = UUID(), y = UUID(), o = UUID()
        let now = date(c, 2026, 5, 10, 12)
        // Input in newest-first order
        let g = group([(t, date(c, 2026, 5, 10, 8)), (y, date(c, 2026, 5, 9, 8)), (o, date(c, 2026, 4, 1, 8))], c, now)
        XCTAssertEqual(g.map(\.ids), [[t], [y], [o]])
        XCTAssertTrue(g[0].day > g[1].day && g[1].day > g[2].day)
    }

    func testNewestDayFirstEvenIfInputUnsorted() {
        let c = cal("UTC"); let o = UUID(), t = UUID()
        let g = group([(o, date(c, 2026, 4, 1, 8)), (t, date(c, 2026, 5, 10, 8))], c, date(c, 2026, 5, 10, 12))
        XCTAssertEqual(g.map(\.ids), [[t], [o]])
    }

    func testMidnightBoundary() {
        let c = cal("UTC"); let late = UUID(), early = UUID()
        let g = group([(early, date(c, 2026, 5, 10, 0, 0, 0)), (late, date(c, 2026, 5, 9, 23, 59, 59))],
                      c, date(c, 2026, 5, 10, 12))
        XCTAssertEqual(g.count, 2)
        XCTAssertEqual(g[0].ids, [early])
        XCTAssertEqual(g[1].ids, [late])
    }

    func testTimeZoneDecidesDay() {
        // 2026-05-10 23:30 UTC is already 05-11 in Tokyo, still 05-10 in UTC.
        let utc = cal("UTC"), tokyo = cal("Asia/Tokyo")
        let instant = date(utc, 2026, 5, 10, 23, 30)
        let other = date(utc, 2026, 5, 10, 1, 0)   // 10:00 Tokyo on 05-10
        let a = UUID(), b = UUID()
        let items = [(id: a, date: instant), (id: b, date: other)]
        XCTAssertEqual(group(items, utc, instant).count, 1)
        XCTAssertEqual(group(items, tokyo, instant).count, 2)
    }

    func testFutureDateOwnGroup() {
        let c = cal("UTC"); let f = UUID(), t = UUID()
        let g = group([(f, date(c, 2026, 5, 12, 8)), (t, date(c, 2026, 5, 10, 8))], c, date(c, 2026, 5, 10, 12))
        XCTAssertEqual(g.count, 2)
        XCTAssertEqual(g[0].ids, [f])
    }

    func testDSTSpringForwardDayIsOneGroup() {
        let c = cal("America/New_York")  // 2026-03-08 has 23 hours
        let a = UUID(), b = UUID(), prev = UUID()
        let g = group([(a, date(c, 2026, 3, 8, 23, 30)), (b, date(c, 2026, 3, 8, 0, 15)), (prev, date(c, 2026, 3, 7, 23, 59))],
                      c, date(c, 2026, 3, 9, 10))
        XCTAssertEqual(g.count, 2)
        XCTAssertEqual(g[0].ids, [a, b])
        XCTAssertEqual(g[1].ids, [prev])
    }

    func testDSTFallBackDayIsOneGroup() {
        let c = cal("America/New_York")  // 2026-11-01 has 25 hours
        let a = UUID(), b = UUID()
        let g = group([(a, date(c, 2026, 11, 1, 23, 30)), (b, date(c, 2026, 11, 1, 0, 30))], c, date(c, 2026, 11, 1, 12))
        XCTAssertEqual(g.count, 1)
        XCTAssertEqual(g[0].ids, [a, b])
    }

    func testYesterdayAcrossDST() {
        let c = cal("America/New_York")
        let now = date(c, 2026, 3, 9, 0, 30)
        let day = date(c, 2026, 3, 8, 12)
        XCTAssertEqual(MeetingDayGrouping.headerTitle(for: day, calendar: c, now: now), "Yesterday")
    }

    func testAllIDsPreservedExactlyOnce() {
        let c = cal("UTC")
        let ids = (0..<20).map { _ in UUID() }
        let items = ids.enumerated().map { (id: $0.element, date: date(c, 2026, 5, 1 + $0.offset % 5, $0.offset)) }
        let g = group(items, c, date(c, 2026, 5, 10))
        XCTAssertEqual(Set(g.flatMap(\.ids)), Set(ids))
        XCTAssertEqual(g.flatMap(\.ids).count, ids.count)
    }

    func testRepeatedCallsSameResult() {
        let c = cal("UTC"); let id = UUID()
        let items = [(id: id, date: date(c, 2026, 5, 10, 9))]
        let now = date(c, 2026, 5, 10, 12)
        XCTAssertEqual(group(items, c, now), group(items, c, now))
    }

    // MARK: headerTitle
    func testHeaderToday() {
        let c = cal("UTC"); let now = date(c, 2026, 5, 10, 15)
        XCTAssertEqual(MeetingDayGrouping.headerTitle(for: date(c, 2026, 5, 10), calendar: c, now: now), "Today")
        XCTAssertEqual(MeetingDayGrouping.headerTitle(for: date(c, 2026, 5, 10, 23, 59, 59), calendar: c, now: now), "Today")
    }
    func testHeaderYesterday() {
        let c = cal("UTC"); let now = date(c, 2026, 5, 10, 0, 0, 1)
        XCTAssertEqual(MeetingDayGrouping.headerTitle(for: date(c, 2026, 5, 9, 23, 59), calendar: c, now: now), "Yesterday")
    }
    func testHeaderOlderIsNeitherAndNonEmpty() {
        let c = cal("UTC"); let now = date(c, 2026, 5, 10, 15)
        let s = MeetingDayGrouping.headerTitle(for: date(c, 2026, 5, 8), calendar: c, now: now)
        XCTAssertFalse(s.isEmpty)
        XCTAssertNotEqual(s, "Today")
        XCTAssertNotEqual(s, "Yesterday")
        XCTAssertTrue(s.contains("8"))
    }
    func testHeaderFutureIsNotTodayOrYesterday() {
        let c = cal("UTC"); let now = date(c, 2026, 5, 10, 15)
        let s = MeetingDayGrouping.headerTitle(for: date(c, 2026, 5, 11), calendar: c, now: now)
        XCTAssertNotEqual(s, "Today")
        XCTAssertNotEqual(s, "Yesterday")
    }
    func testHeaderTimeZoneBoundary() {
        // Same instant: 2026-05-10 16:00 UTC. Tokyo = 05-11 01:00, so "now" is 05-11 there.
        let utc = cal("UTC"), tokyo = cal("Asia/Tokyo")
        let now = date(utc, 2026, 5, 10, 16)
        let day = date(utc, 2026, 5, 10, 8) // 17:00 Tokyo on 05-10
        XCTAssertEqual(MeetingDayGrouping.headerTitle(for: day, calendar: utc, now: now), "Today")
        XCTAssertEqual(MeetingDayGrouping.headerTitle(for: day, calendar: tokyo, now: now), "Yesterday")
    }
    func testHeaderMonthAndYearBoundary() {
        let c = cal("UTC"); let now = date(c, 2026, 1, 1, 10)
        XCTAssertEqual(MeetingDayGrouping.headerTitle(for: date(c, 2025, 12, 31, 20), calendar: c, now: now), "Yesterday")
    }
}

@MainActor
final class MeetingListFilterApplyTests: XCTestCase {
    private var container: ModelContainer!

    override func setUpWithError() throws {
        container = try ModelContainer(
            for: Meeting.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true)
        )
    }
    override func tearDownWithError() throws { container = nil }

    private func make(_ title: String, _ transcript: String = "") -> Meeting {
        let m = Meeting(audioFilePath: "nonexistent/\(UUID().uuidString).m4a", title: title)
        m.transcript = transcript
        container.mainContext.insert(m)
        return m
    }
    private func ids(_ ms: [Meeting]) -> [UUID] { ms.map(\.id) }

    func testNilQueryReturnsAll() {
        let ms = [make("A"), make("B")]
        XCTAssertEqual(ids(MeetingListFilter.apply(ms, query: nil)), ids(ms))
    }
    func testEmptyAndWhitespaceQueryReturnAll() {
        let ms = [make("A"), make("B", "x")]
        XCTAssertEqual(ids(MeetingListFilter.apply(ms, query: "")), ids(ms))
        XCTAssertEqual(ids(MeetingListFilter.apply(ms, query: "   \t\n")), ids(ms))
    }
    func testEmptyInput() {
        XCTAssertTrue(MeetingListFilter.apply([], query: "a").isEmpty)
        XCTAssertTrue(MeetingListFilter.apply([], query: nil).isEmpty)
    }
    func testTitleOnlyMatch() {
        let hit = make("Budget review", "nothing")
        _ = make("Other", "nothing")
        XCTAssertEqual(ids(MeetingListFilter.apply([hit, make("Zed")], query: "budget")), [hit.id])
    }
    func testTranscriptOnlyMatch() {
        let hit = make("Untitled", "we discussed the roadmap")
        let miss = make("Roadmap-free", "nothing here")
        XCTAssertEqual(ids(MeetingListFilter.apply([miss, hit], query: "discussed")), [hit.id])
    }
    func testTitleAndTranscriptBothMatchReturnedOnce() {
        let m = make("alpha", "alpha again")
        XCTAssertEqual(ids(MeetingListFilter.apply([m], query: "alpha")), [m.id])
    }
    func testCaseAndDiacriticInsensitive() {
        let a = make("Café Sync")
        let b = make("x", "Résumé")
        let c = make("nope")
        XCTAssertEqual(ids(MeetingListFilter.apply([a, b, c], query: "CAFE")), [a.id])
        XCTAssertEqual(ids(MeetingListFilter.apply([a, b, c], query: "resume")), [b.id])
    }
    func testQueryIsTrimmed() {
        let a = make("Budget")
        XCTAssertEqual(ids(MeetingListFilter.apply([a, make("Zed")], query: "  budget  ")), [a.id])
    }
    func testNoMatchReturnsEmpty() {
        XCTAssertEqual(MeetingListFilter.apply([make("A", "b"), make("C")], query: "zzz").count, 0)
    }
    func testOrderPreserved() {
        let a = make("note 3"), b = make("note 1"), c = make("skip"), d = make("note 2")
        XCTAssertEqual(ids(MeetingListFilter.apply([a, b, c, d], query: "note")), [a.id, b.id, d.id])
    }
    func testSpecialCharacterQueryDoesNotCrashAndIsLiteral() {
        let a = make("Q&A (draft)")
        XCTAssertEqual(ids(MeetingListFilter.apply([a, make("QA draft")], query: "(draft)")), [a.id])
        XCTAssertTrue(MeetingListFilter.apply([a], query: "[").isEmpty)
    }
    func testRepeatedCallsSameResultAndInputNotMutated() {
        let ms = [make("b match"), make("a"), make("c match")]
        let before = ids(ms)
        let r1 = MeetingListFilter.apply(ms, query: "match")
        let r2 = MeetingListFilter.apply(ms, query: "match")
        XCTAssertEqual(ids(r1), ids(r2))
        XCTAssertEqual(ids(r1), [ms[0].id, ms[2].id])
        XCTAssertEqual(ids(ms), before)
        XCTAssertEqual(ms.map(\.title), ["b match", "a", "c match"])
    }
    func testLongTranscriptNeedleFound() {
        let big = String(repeating: "lorem ipsum ", count: 20000) + "needle"
        let hit = make("t", big)
        XCTAssertEqual(ids(MeetingListFilter.apply([hit, make("u", "lorem")], query: "needle")), [hit.id])
    }
}
