import XCTest
@testable import BoringMeeting

final class RecordingFolderPolicyFailedStopTests: XCTestCase {
    private typealias Entry = (name: String, bytes: Int64)
    private let limit = RecordingFolderPolicy.headerOnlyBytes

    private func check(_ e: [Entry]) -> Bool {
        RecordingFolderPolicy.isDiscardableAfterFailedStop(entries: e)
    }

    func testThresholdConstant() {
        XCTAssertEqual(limit, 65_536)
    }

    func testEmptyFolderIsDiscardable() {
        XCTAssertTrue(check([]))
    }

    func testHeaderOnlyMicAndSystemDiscardable() {
        XCTAssertTrue(check([("mic.caf", 4_096), ("system.caf", 4_096)]))
    }

    func testSingleSmallFileDiscardable() {
        XCTAssertTrue(check([("mic.caf", 100)]))
        XCTAssertTrue(check([("system.caf", 0)]))
    }

    /// The bug: each file is below the threshold but together they hold real audio.
    func testTwoFilesEachBelowThresholdButSumAboveIsNotDiscardable() {
        let e: [Entry] = [("mic.caf", 40_000), ("system.caf", 40_000)]
        XCTAssertFalse(check(e))
    }

    func testSumBoundary() {
        XCTAssertTrue(check([("mic.caf", 32_768), ("system.caf", 32_767)]))   // 65_535
        XCTAssertFalse(check([("mic.caf", 32_768), ("system.caf", 32_768)]))  // 65_536
        XCTAssertTrue(check([("mic.caf", limit - 1)]))
        XCTAssertFalse(check([("mic.caf", limit)]))
    }

    func testSingleLargeFileNotDiscardable() {
        XCTAssertFalse(check([("mic.caf", 5_000_000)]))
    }

    func testUnknownNameNotDiscardable() {
        XCTAssertFalse(check([("mixed.caf", 1_000)]))
        XCTAssertFalse(check([("mixed.caf", 5_000_000)]))
        XCTAssertFalse(check([("mic.caf", 100), ("notes.txt", 10)]))
    }

    func testIdempotent() {
        let e: [Entry] = [("mic.caf", 40_000), ("system.caf", 40_000)]
        XCTAssertEqual(check(e), check(e))
        let s: [Entry] = [("mic.caf", 10)]
        XCTAssertEqual(check(s), check(s))
        XCTAssertTrue(check(s))
    }

    func testNoOverflowOnHugeSizes() {
        XCTAssertFalse(check([("mic.caf", Int64.max), ("system.caf", Int64.max)]))
    }

    func testStricterThanIsDiscardable() {
        let e: [Entry] = [("mic.caf", 40_000), ("system.caf", 40_000)]
        // Documents the contract: after-failed-stop result implies isDiscardable.
        if check(e) { XCTAssertTrue(RecordingFolderPolicy.isDiscardable(entries: e)) }
    }
}
