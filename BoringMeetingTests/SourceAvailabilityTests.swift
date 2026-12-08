import XCTest
@testable import BoringMeeting

final class SourceAvailabilityTests: XCTestCase {
    private func make(_ mic: SourceAvailability.State, _ sys: SourceAvailability.State) -> SourceAvailability {
        SourceAvailability(microphone: mic, systemAudio: sys)
    }
    private let both = SourceAvailability(microphone: .attached, systemAudio: .attached)

    func testInitialStateAndAttachedSet() {
        XCTAssertEqual(both.attached, [.microphone, .systemAudio])
        XCTAssertNil(both.allAbsentSince)
        XCTAssertEqual(both.state(.microphone), .attached)
        XCTAssertEqual(both.state(.systemAudio), .attached)
    }

    func testAttachedSetWithOneAbsent() {
        let a = make(.absent(since: 0, retry: true), .attached)
        XCTAssertEqual(a.attached, [.systemAudio])
        let b = make(.attached, .absent(since: 0, retry: true))
        XCTAssertEqual(b.attached, [.microphone])
    }

    func testMarkAbsentSetsStateAndRetryFlag() {
        var a = both
        a.markAbsent(.microphone, at: 5, retry: true)
        XCTAssertEqual(a.state(.microphone), .absent(since: 5, retry: true))
        XCTAssertEqual(a.state(.systemAudio), .attached)
        a.markAbsent(.systemAudio, at: 6, retry: false)
        XCTAssertEqual(a.state(.systemAudio), .absent(since: 6, retry: false))
    }

    func testMarkAbsentKeepsEarlierSince() {
        var a = both
        a.markAbsent(.microphone, at: 5, retry: true)
        a.markAbsent(.microphone, at: 9, retry: true)
        XCTAssertEqual(a.state(.microphone), .absent(since: 5, retry: true))
    }

    func testMarkAbsentTwiceIsNoOpEvenWithDifferentRetryOrEarlierTime() {
        var a = both
        a.markAbsent(.microphone, at: 5, retry: true)
        let snapshot = a
        a.markAbsent(.microphone, at: 2, retry: false)
        XCTAssertEqual(a, snapshot)
    }

    func testMarkAttachedClears() {
        var a = make(.absent(since: 3, retry: true), .attached)
        a.markAttached(.microphone)
        XCTAssertEqual(a, both)
    }

    func testMarkAttachedOnAttachedIsNoOp() {
        var a = both
        a.markAttached(.systemAudio)
        XCTAssertEqual(a, both)
    }

    func testReabsentAfterAttachGetsNewSince() {
        var a = both
        a.markAbsent(.microphone, at: 5, retry: true)
        a.markAttached(.microphone)
        a.markAbsent(.microphone, at: 20, retry: true)
        XCTAssertEqual(a.state(.microphone), .absent(since: 20, retry: true))
    }

    func testAllAbsentSinceIsLaterSince() {
        XCTAssertEqual(make(.absent(since: 3, retry: true), .absent(since: 8, retry: true)).allAbsentSince, 8)
        XCTAssertEqual(make(.absent(since: 8, retry: false), .absent(since: 3, retry: true)).allAbsentSince, 8)
        XCTAssertEqual(make(.absent(since: 4, retry: true), .absent(since: 4, retry: true)).allAbsentSince, 4)
    }

    func testAllAbsentSinceNilWhenAnyAttached() {
        XCTAssertNil(make(.absent(since: 3, retry: true), .attached).allAbsentSince)
        XCTAssertNil(make(.attached, .absent(since: 3, retry: true)).allAbsentSince)
    }

    func testAllAbsentViaMutation() {
        var a = both
        a.markAbsent(.microphone, at: 10, retry: true)
        a.markAbsent(.systemAudio, at: 30, retry: true)
        XCTAssertEqual(a.allAbsentSince, 30)
        XCTAssertEqual(a.attached, [])
        a.markAttached(.microphone)
        XCTAssertNil(a.allAbsentSince)
    }

    func testRetryFlagPreservedAtInit() {
        let a = make(.absent(since: 0, retry: false), .absent(since: 0, retry: true))
        XCTAssertEqual(a.state(.microphone), .absent(since: 0, retry: false))
        XCTAssertEqual(a.state(.systemAudio), .absent(since: 0, retry: true))
    }

    func testEquatableDistinguishesRetryAndSince() {
        XCTAssertNotEqual(SourceAvailability.State.absent(since: 1, retry: true), .absent(since: 1, retry: false))
        XCTAssertNotEqual(SourceAvailability.State.absent(since: 1, retry: true), .absent(since: 2, retry: true))
        XCTAssertNotEqual(SourceAvailability.State.attached, .absent(since: 0, retry: true))
    }

    // MARK: AllLostPolicy

    private func bothAbsent(_ m: TimeInterval, _ s: TimeInterval) -> SourceAvailability {
        make(.absent(since: m, retry: true), .absent(since: s, retry: true))
    }

    func testGraceDefaultIs120() {
        XCTAssertEqual(AllLostPolicy.grace, 120)
    }

    func testNilKeepsWaiting() {
        XCTAssertEqual(AllLostPolicy.decide(both, nowElapsed: 10_000), .keepWaiting)
    }

    func testOneAttachedKeepsWaitingForever() {
        let a = make(.absent(since: 0, retry: true), .attached)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 100_000), .keepWaiting)
        let b = make(.attached, .absent(since: 0, retry: true))
        XCTAssertEqual(AllLostPolicy.decide(b, nowElapsed: 100_000), .keepWaiting)
    }

    func testBoundaryAtGraceInclusive() {
        let a = bothAbsent(10, 20)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 20 + 119.999), .keepWaiting)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 20 + 120), .stop(atElapsed: 20))
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 20 + 121), .stop(atElapsed: 20))
    }

    func testStopCarriesMomentLastSourceWentAway() {
        XCTAssertEqual(AllLostPolicy.decide(bothAbsent(50, 10), nowElapsed: 500), .stop(atElapsed: 50))
        XCTAssertEqual(AllLostPolicy.decide(bothAbsent(10, 50), nowElapsed: 500), .stop(atElapsed: 50))
    }

    func testGraceMeasuredFromLaterSinceNotEarlier() {
        // earlier source lost long ago, last one just now: still waiting
        XCTAssertEqual(AllLostPolicy.decide(bothAbsent(0, 200), nowElapsed: 250), .keepWaiting)
    }

    func testCustomGrace() {
        let a = bothAbsent(5, 5)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 14.9, grace: 10), .keepWaiting)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 15, grace: 10), .stop(atElapsed: 5))
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 5, grace: 0), .stop(atElapsed: 5))
    }

    func testDecideIsRepeatable() {
        let a = bothAbsent(5, 5)
        let first = AllLostPolicy.decide(a, nowElapsed: 200)
        XCTAssertEqual(first, AllLostPolicy.decide(a, nowElapsed: 200))
        XCTAssertEqual(first, .stop(atElapsed: 5))
    }

    func testReturnWithinGraceThenLostAgainRestartsGrace() {
        var a = bothAbsent(10, 10)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 100), .keepWaiting)
        a.markAttached(.microphone)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 1000), .keepWaiting)
        a.markAbsent(.microphone, at: 1000, retry: true)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 1100), .keepWaiting)
        XCTAssertEqual(AllLostPolicy.decide(a, nowElapsed: 1120), .stop(atElapsed: 1000))
    }

    func testNonFiniteNowDoesNotCrash() {
        let a = bothAbsent(5, 5)
        _ = AllLostPolicy.decide(a, nowElapsed: .nan)
        _ = AllLostPolicy.decide(a, nowElapsed: .infinity)
        _ = AllLostPolicy.decide(a, nowElapsed: -.infinity)
    }
}
