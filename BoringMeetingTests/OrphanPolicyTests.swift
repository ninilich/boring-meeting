import XCTest
@testable import BoringMeeting

final class OrphanPolicyTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let old = 3600.0

    private func folder(_ name: String, files: [(String, Int64)] = [("mic.caf", 1_000_000)],
                        age: TimeInterval = 3600, seconds: Double? = 60) -> RecordingFolderInfo {
        RecordingFolderInfo(
            name: name,
            url: URL(fileURLWithPath: "/tmp/fake-root/\(name)"),
            files: files.map { .init(name: $0.0, bytes: $0.1) },
            totalBytes: files.reduce(0) { $0 + $1.1 },
            newestModification: now.addingTimeInterval(-age),
            audioSeconds: seconds
        )
    }

    // MARK: constants

    func testConstants() {
        XCTAssertEqual(OrphanPolicy.minAge, 300)
        XCTAssertEqual(OrphanPolicy.minAudioSeconds, 3)
        XCTAssertEqual(OrphanPolicy.maxActionsPerLaunch, 20)
    }

    // MARK: C3

    func testPlanEmptyInput() {
        XCTAssertTrue(OrphanPolicy.plan(folders: [], knownFolderNames: [], now: now).isEmpty)
    }

    func testPlanExcludesKnownFolders() {
        let plan = OrphanPolicy.plan(
            folders: [folder("recording_a"), folder("recording_b")],
            knownFolderNames: ["recording_a"], now: now)
        XCTAssertEqual(plan.map(\.folder.name), ["recording_b"])
    }

    func testPlanExcludesYoungFolders() {
        let plan = OrphanPolicy.plan(
            folders: [folder("recording_young", age: 299), folder("recording_fresh", age: 0)],
            knownFolderNames: [], now: now)
        XCTAssertTrue(plan.isEmpty)
    }

    func testPlanIncludesFolderExactlyAtMinAge() {
        let plan = OrphanPolicy.plan(folders: [folder("recording_edge", age: 300)], knownFolderNames: [], now: now)
        XCTAssertEqual(plan.map(\.folder.name), ["recording_edge"])
    }

    func testPlanExcludesNonPrefixedNames() {
        let plan = OrphanPolicy.plan(
            folders: [folder("notes"), folder("Recording_upper"), folder("my_recording_1"), folder("recording_ok")],
            knownFolderNames: [], now: now)
        XCTAssertEqual(plan.map(\.folder.name), ["recording_ok"])
    }

    func testPlanFutureModificationDateIsTreatedAsYoung() {
        let plan = OrphanPolicy.plan(folders: [folder("recording_future", age: -1000)], knownFolderNames: [], now: now)
        XCTAssertTrue(plan.isEmpty)
    }

    func testPlanActionsMatchActionFor() {
        let big = folder("recording_big")
        let empty = folder("recording_empty", files: [], seconds: nil)
        let plan = OrphanPolicy.plan(folders: [big, empty], knownFolderNames: [], now: now)
        XCTAssertEqual(plan.count, 2)
        for item in plan {
            XCTAssertEqual(item.action, OrphanPolicy.action(for: item.folder))
        }
    }

    // MARK: C4

    func testActionHeaderOnlyDeletesOutright() {
        let f = folder("recording_h", files: [("mic.caf", 4096), ("system.caf", 4096)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .deleteOutright)
    }

    func testActionEmptyFolderDeletesOutright() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_e", files: [], seconds: nil)), .deleteOutright)
    }

    func testActionShortAudioDeletesOutright() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_s", seconds: 2.9)), .deleteOutright)
    }

    func testActionZeroSecondsAudioDeletesOutright() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_z", seconds: 0)), .deleteOutright)
    }

    func testActionExactlyThreeSecondsGoesToTrash() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_t", seconds: 3.0)), .moveToTrash)
    }

    func testActionLongAudioGoesToTrash() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_l", seconds: 1800)), .moveToTrash)
    }

    func testActionUnreadableLargeGoesToTrash() {
        let f = folder("recording_u", files: [("mic.caf", 5_000_000)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .moveToTrash)
    }

    func testActionUnreadableAtHeaderBoundaryGoesToTrash() {
        // headerOnlyBytes is the exclusive upper bound for "discardable"
        let f = folder("recording_b", files: [("mic.caf", RecordingFolderPolicy.headerOnlyBytes)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .moveToTrash)
    }

    func testActionUnreadableJustUnderHeaderBoundaryDeletes() {
        let f = folder("recording_b2", files: [("mic.caf", RecordingFolderPolicy.headerOnlyBytes - 1)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .deleteOutright)
    }

    // MARK: C5

    private func many(_ n: Int) -> [RecordingFolderInfo] {
        (0..<n).map { folder(String(format: "recording_%03d", $0)) }
    }

    func testPlanWithExactlyCapProcessesAll() {
        let plan = OrphanPolicy.plan(folders: many(20), knownFolderNames: [], now: now)
        XCTAssertEqual(plan.count, 20)
    }

    func testPlanOverCapReturnsEmpty() {
        XCTAssertTrue(OrphanPolicy.plan(folders: many(21), knownFolderNames: [], now: now).isEmpty)
    }

    func testCapCountsOnlyQualifyingFolders() {
        // 21 folders, but 5 are known and 3 too young: 13 qualify -> processed
        var folders = many(21)
        folders[0] = folder("recording_000", age: 10)
        folders[1] = folder("recording_001", age: 10)
        folders[2] = folder("recording_002", age: 10)
        let known = Set((3..<8).map { String(format: "recording_%03d", $0) })
        let plan = OrphanPolicy.plan(folders: folders, knownFolderNames: known, now: now)
        XCTAssertEqual(plan.count, 13)
    }

    func testCapAppliesWhenManyQualifyAmongNonQualifying() {
        let folders = many(21) + [folder("junk"), folder("recording_young", age: 1)]
        XCTAssertTrue(OrphanPolicy.plan(folders: folders, knownFolderNames: [], now: now).isEmpty)
    }

    // MARK: C6

    func testIdempotenceOnceFoldersAreKnown() {
        let folders = [folder("recording_a"), folder("recording_b", files: [], seconds: nil)]
        let first = OrphanPolicy.plan(folders: folders, knownFolderNames: [], now: now)
        XCTAssertEqual(first.count, 2)
        let second = OrphanPolicy.plan(folders: folders, knownFolderNames: Set(first.map(\.folder.name)), now: now)
        XCTAssertTrue(second.isEmpty)
    }

    func testIdempotenceOnceFoldersAreRemoved() {
        let folders = [folder("recording_a")]
        XCTAssertEqual(OrphanPolicy.plan(folders: folders, knownFolderNames: [], now: now).count, 1)
        XCTAssertTrue(OrphanPolicy.plan(folders: [], knownFolderNames: [], now: now).isEmpty)
    }

    func testPlanIsPureAndRepeatable() {
        let folders = many(5)
        let a = OrphanPolicy.plan(folders: folders, knownFolderNames: [], now: now)
        let b = OrphanPolicy.plan(folders: folders, knownFolderNames: [], now: now)
        XCTAssertEqual(a.map(\.folder), b.map(\.folder))
        XCTAssertEqual(a.map(\.action), b.map(\.action))
    }

    // MARK: adversarial

    func testKnownNamesAreCaseSensitiveExactMatch() {
        let plan = OrphanPolicy.plan(folders: [folder("recording_A")], knownFolderNames: ["recording_a"], now: now)
        XCTAssertEqual(plan.count, 1)
    }

    // MARK: hasUnaccountedData

    private func unaccounted(_ name: String, files: [(String, Int64)] = [], seconds: Double? = nil) -> RecordingFolderInfo {
        var f = folder(name, files: files, seconds: seconds)
        f.hasUnaccountedData = true
        return f
    }

    func testHasUnaccountedDataDefaultsFalse() {
        XCTAssertFalse(folder("recording_a").hasUnaccountedData)
    }

    func testUnaccountedDataForcesTrashOverEmptyRule() {
        XCTAssertEqual(OrphanPolicy.action(for: unaccounted("recording_n")), .moveToTrash)
    }

    func testUnaccountedDataForcesTrashOverShortAudioRule() {
        let f = unaccounted("recording_s", files: [("mic.caf", 100_000)], seconds: 2)
        XCTAssertEqual(OrphanPolicy.action(for: f), .moveToTrash)
    }

    func testUnaccountedDataForcesTrashOverHeaderOnlyRule() {
        let f = unaccounted("recording_h", files: [("mic.caf", 100)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .moveToTrash)
    }

    func testPlanCarriesTrashForUnaccountedFolder() {
        let plan = OrphanPolicy.plan(folders: [unaccounted("recording_n")], knownFolderNames: [], now: now)
        XCTAssertEqual(plan.map(\.action), [.moveToTrash])
    }

    // MARK: shouldSkipSweep

    func testShouldSkipSweepTruthTable() {
        XCTAssertFalse(OrphanPolicy.shouldSkipSweep(meetingCount: 0, folderCount: 0))
        XCTAssertTrue(OrphanPolicy.shouldSkipSweep(meetingCount: 0, folderCount: 1))
        XCTAssertTrue(OrphanPolicy.shouldSkipSweep(meetingCount: 0, folderCount: 50))
        XCTAssertFalse(OrphanPolicy.shouldSkipSweep(meetingCount: 5, folderCount: 0))
        XCTAssertFalse(OrphanPolicy.shouldSkipSweep(meetingCount: 5, folderCount: 5))
        XCTAssertFalse(OrphanPolicy.shouldSkipSweep(meetingCount: 1, folderCount: 1))
    }

    // MARK: knownFolderNames(fromAudioPath:)

    func testKnownNamesRelative() {
        XCTAssertEqual(OrphanPolicy.knownFolderNames(fromAudioPath: "recording_X/mixed.caf"), ["recording_X"])
    }

    func testKnownNamesAbsolute() {
        XCTAssertEqual(
            OrphanPolicy.knownFolderNames(fromAudioPath: "/Users/u/Library/Application Support/BoringMeeting/Recordings/recording_X/mixed.caf"),
            ["recording_X"])
    }

    func testKnownNamesDotSlashAndNested() {
        XCTAssertEqual(OrphanPolicy.knownFolderNames(fromAudioPath: "./recording_X/a/b.caf"), ["recording_X"])
    }

    func testKnownNamesNoMatchAndEmpty() {
        XCTAssertEqual(OrphanPolicy.knownFolderNames(fromAudioPath: "other/mixed.caf"), [])
        XCTAssertEqual(OrphanPolicy.knownFolderNames(fromAudioPath: ""), [])
        XCTAssertEqual(OrphanPolicy.knownFolderNames(fromAudioPath: "/"), [])
    }

    func testKnownNamesMultipleComponentsAll() {
        XCTAssertEqual(
            Set(OrphanPolicy.knownFolderNames(fromAudioPath: "/x/recording_A/recording_B/m.caf")),
            ["recording_A", "recording_B"])
    }

    func testKnownNamesLastComponentWithPrefixIsIncluded() {
        // Spec says "every path component with the recording_ prefix"; the file name is a component.
        XCTAssertEqual(OrphanPolicy.knownFolderNames(fromAudioPath: "x/recording_foo.caf"), ["recording_foo.caf"])
    }

    func testKnownNamesIsCaseSensitive() {
        XCTAssertEqual(OrphanPolicy.knownFolderNames(fromAudioPath: "Recording_X/m.caf"), [])
    }
}
