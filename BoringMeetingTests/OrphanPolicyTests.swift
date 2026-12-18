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

    // MARK: empty input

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

    // MARK: header-only files

    func testActionHeaderOnlyDeletesOutright() {
        let f = folder("recording_h", files: [("mic.caf", 4096), ("system.caf", 4096)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .deleteOutright)
    }

    func testActionEmptyFolderDeletesOutright() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_e", files: [], seconds: nil)), .deleteOutright)
    }

    func testActionShortAudioWithLargeBytesKeeps() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_s", seconds: 2.9)), .keepUnfinished)
    }

    func testActionZeroSecondsWithLargeBytesKeeps() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_z", seconds: 0)), .keepUnfinished)
    }

    func testActionShortAudioSmallBytesDeletes() {
        let f = folder("recording_s2", files: [("mic.caf", 4096)], seconds: 2.9)
        XCTAssertEqual(OrphanPolicy.action(for: f), .deleteOutright)
    }

    func testActionZeroSecondsSmallBytesDeletes() {
        let f = folder("recording_z2", files: [("mic.caf", 4096)], seconds: 0)
        XCTAssertEqual(OrphanPolicy.action(for: f), .deleteOutright)
    }

    // bogus length from an unfinalized CAF
    func testL2BogusShortLengthWithOneMegabyteKeeps() {
        let f = folder("recording_bogus", files: [("mic.caf", 1_000_000)], seconds: 0.5)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    // genuine junk
    func testL3JunkBothHeaderOnlyDeletes() {
        let f = folder("recording_junk", files: [("mic.caf", 4096), ("system.caf", 4096)], seconds: 0.2)
        XCTAssertEqual(OrphanPolicy.action(for: f), .deleteOutright)
    }

    // saveMeeting failed after a good mix
    func testL4MixedCafWithDataKeeps() {
        let f = folder("recording_mixed", files: [("mic.caf", 2_000_000), ("system.caf", 2_000_000), ("mixed.caf", 3_000_000)], seconds: 120)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testMixedCafWithDataAndShortBogusLengthKeeps() {
        let f = folder("recording_mixed2", files: [("mixed.caf", 500_000)], seconds: 0.1)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    // quit during mix, or stop failed with large system.caf and small mic.caf
    func testL1QuitDuringMixKeeps() {
        let f = folder("recording_quit", files: [("mic.caf", 3_000_000), ("system.caf", 4_000_000)], seconds: 60)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testL5LargeSystemSmallMicKeeps() {
        let f = folder("recording_l5", files: [("mic.caf", 4096), ("system.caf", 5_000_000)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testNilSecondsWithDataKeeps() {
        let f = folder("recording_nil", files: [("mic.caf", 200_000)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    // I1 / I2 property-style loops around the header-only threshold
    private let sizesAroundBoundary: [Int64] = [0, 1, 65_534, 65_535, 65_536, 65_537, 100_000]
    private let secondsCases: [Double?] = [nil, 0, 0.5, 2.9, 3, 60]

    func testI1FileAtOrAboveThresholdNeverDeletes() {
        for size in sizesAroundBoundary where size >= RecordingFolderPolicy.headerOnlyBytes {
            for secs in secondsCases {
                for name in ["mic.caf", "system.caf", "mixed.caf"] {
                    let f = folder("recording_i1", files: [(name, size)], seconds: secs)
                    XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished, "\(name) \(size) \(String(describing: secs))")
                }
            }
        }
    }

    func testI2DeleteOnlyWhenTotalBelowThreshold() {
        for a in sizesAroundBoundary {
            for b in sizesAroundBoundary {
                for secs in secondsCases {
                    let f = folder("recording_i2", files: [("mic.caf", a), ("system.caf", b)], seconds: secs)
                    if OrphanPolicy.action(for: f) == .deleteOutright {
                        XCTAssertLessThan(f.totalBytes, RecordingFolderPolicy.headerOnlyBytes, "\(a)+\(b) \(String(describing: secs))")
                    }
                }
            }
        }
    }

    func testI1UnaccountedDataNeverDeletes() {
        for size in sizesAroundBoundary {
            for secs in secondsCases {
                let f = unaccounted("recording_i1u", files: [("mic.caf", size)], seconds: secs)
                XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
            }
        }
    }

    func testShortDurationByteBoundary() {
        let under = folder("recording_u", files: [("mic.caf", 65_535)], seconds: 1)
        let at = folder("recording_a", files: [("mic.caf", 65_536)], seconds: 1)
        XCTAssertEqual(OrphanPolicy.action(for: under), .deleteOutright)
        XCTAssertEqual(OrphanPolicy.action(for: at), .keepUnfinished)
    }

    // Total-level: each file is under the threshold but the total is not.
    // NOTE: the per-file rule conflicts with the total rule; this test follows the total rule.
    func testTwoSmallFilesWithLargeTotalShortDurationKeeps() {
        let f = folder("recording_sum", files: [("mic.caf", 40_000), ("system.caf", 40_000)], seconds: 1)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testTwoSmallFilesWithLargeTotalNilSecondsKeeps() {
        let f = folder("recording_sum2", files: [("mic.caf", 40_000), ("system.caf", 40_000)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testActionExactlyThreeSecondsKeeps() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_t", seconds: 3.0)), .keepUnfinished)
    }

    func testActionLongAudioKeeps() {
        XCTAssertEqual(OrphanPolicy.action(for: folder("recording_l", seconds: 1800)), .keepUnfinished)
    }

    func testActionUnreadableLargeKeeps() {
        let f = folder("recording_u", files: [("mic.caf", 5_000_000)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testActionUnreadableAtHeaderBoundaryKeeps() {
        // headerOnlyBytes is the exclusive upper bound for "discardable"
        let f = folder("recording_b", files: [("mic.caf", RecordingFolderPolicy.headerOnlyBytes)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testActionUnreadableJustUnderHeaderBoundaryDeletes() {
        let f = folder("recording_b2", files: [("mic.caf", RecordingFolderPolicy.headerOnlyBytes - 1)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .deleteOutright)
    }

    // MARK: large batches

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

    // MARK: idempotence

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

    func testUnaccountedDataForcesKeepOverEmptyRule() {
        XCTAssertEqual(OrphanPolicy.action(for: unaccounted("recording_n")), .keepUnfinished)
    }

    func testUnaccountedDataForcesKeepOverShortAudioRule() {
        let f = unaccounted("recording_s", files: [("mic.caf", 100_000)], seconds: 2)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testUnaccountedDataForcesKeepOverHeaderOnlyRule() {
        let f = unaccounted("recording_h", files: [("mic.caf", 100)], seconds: nil)
        XCTAssertEqual(OrphanPolicy.action(for: f), .keepUnfinished)
    }

    func testPlanCarriesKeepForUnaccountedFolder() {
        let plan = OrphanPolicy.plan(folders: [unaccounted("recording_n")], knownFolderNames: [], now: now)
        XCTAssertEqual(plan.map(\.action), [.keepUnfinished])
    }

    // MARK: plan mapping and cap with kept folders

    func testPlanMapsKeepAndDelete() {
        let keep = folder("recording_keep")
        let junk = folder("recording_junk", files: [], seconds: nil)
        let plan = OrphanPolicy.plan(folders: [keep, junk], knownFolderNames: [], now: now)
        XCTAssertEqual(plan.first { $0.folder.name == "recording_keep" }?.action, .keepUnfinished)
        XCTAssertEqual(plan.first { $0.folder.name == "recording_junk" }?.action, .deleteOutright)
    }

    func testKeptFoldersCountTowardCap() {
        // 21 kept folders (1 MB each): cap exceeded -> empty plan
        XCTAssertTrue(OrphanPolicy.plan(folders: many(21), knownFolderNames: [], now: now).isEmpty)
        let junk = (0..<21).map { folder(String(format: "recording_%03d", $0), files: [], seconds: nil) }
        XCTAssertTrue(OrphanPolicy.plan(folders: junk, knownFolderNames: [], now: now).isEmpty)
        // mixed 10 kept + 11 junk = 21 candidates -> empty
        let mixed = many(10) + (10..<21).map { folder(String(format: "recording_%03d", $0), files: [], seconds: nil) }
        XCTAssertTrue(OrphanPolicy.plan(folders: mixed, knownFolderNames: [], now: now).isEmpty)
    }

    func testPlanNeverDeletesFoldersWithData() {
        let folders = [folder("recording_a"), unaccounted("recording_b"),
                       folder("recording_c", files: [("mic.caf", 65_536)], seconds: 0)]
        let plan = OrphanPolicy.plan(folders: folders, knownFolderNames: [], now: now)
        XCTAssertEqual(plan.count, 3)
        XCTAssertTrue(plan.allSatisfy { $0.action == .keepUnfinished })
    }

    // MARK: unfinishedFolders 

    func testUnfinishedEmptyInput() {
        XCTAssertTrue(OrphanPolicy.unfinishedFolders(folders: [], knownFolderNames: [], now: now).isEmpty)
    }

    func testUnfinishedIncludesKeptFolder() {
        let r = OrphanPolicy.unfinishedFolders(folders: [folder("recording_a")], knownFolderNames: [], now: now)
        XCTAssertEqual(r.map(\.name), ["recording_a"])
    }

    func testUnfinishedExcludesKnownFolders() {
        let r = OrphanPolicy.unfinishedFolders(
            folders: [folder("recording_a"), folder("recording_b")], knownFolderNames: ["recording_a"], now: now)
        XCTAssertEqual(r.map(\.name), ["recording_b"])
    }

    func testUnfinishedExcludesNonPrefixed() {
        let r = OrphanPolicy.unfinishedFolders(
            folders: [folder("notes"), folder("Recording_X"), folder("my_recording_1")], knownFolderNames: [], now: now)
        XCTAssertTrue(r.isEmpty)
    }

    func testUnfinishedExcludesYoungAndIncludesAtMinAge() {
        let r = OrphanPolicy.unfinishedFolders(
            folders: [folder("recording_young", age: 299), folder("recording_edge", age: 300),
                      folder("recording_future", age: -1000)],
            knownFolderNames: [], now: now)
        XCTAssertEqual(r.map(\.name), ["recording_edge"])
    }

    func testUnfinishedExcludesJunk() {
        let r = OrphanPolicy.unfinishedFolders(
            folders: [folder("recording_empty", files: [], seconds: nil),
                      folder("recording_hdr", files: [("mic.caf", 4096), ("system.caf", 4096)], seconds: 0.2),
                      folder("recording_real")],
            knownFolderNames: [], now: now)
        XCTAssertEqual(r.map(\.name), ["recording_real"])
    }

    func testUnfinishedIncludesBogusShortAndUnaccounted() {
        let r = OrphanPolicy.unfinishedFolders(
            folders: [folder("recording_bogus", seconds: 0.5), unaccounted("recording_unacc")],
            knownFolderNames: [], now: now)
        XCTAssertEqual(Set(r.map(\.name)), ["recording_bogus", "recording_unacc"])
    }

    func testUnfinishedIsNotCapped() {
        XCTAssertEqual(OrphanPolicy.unfinishedFolders(folders: many(30), knownFolderNames: [], now: now).count, 30)
    }

    func testUnfinishedMatchesPlanKeepSubsetWhenUnderCap() {
        let folders = [folder("recording_a"), folder("recording_b", files: [], seconds: nil),
                       unaccounted("recording_c"), folder("recording_d", age: 5)]
        let plan = OrphanPolicy.plan(folders: folders, knownFolderNames: [], now: now)
        let kept = plan.filter { $0.action == .keepUnfinished }.map(\.folder.name)
        let unfinished = OrphanPolicy.unfinishedFolders(folders: folders, knownFolderNames: [], now: now).map(\.name)
        XCTAssertEqual(kept, unfinished)
    }

    func testUnfinishedIsRepeatable() {
        let folders = many(5)
        let a = OrphanPolicy.unfinishedFolders(folders: folders, knownFolderNames: [], now: now)
        let b = OrphanPolicy.unfinishedFolders(folders: folders, knownFolderNames: [], now: now)
        XCTAssertEqual(a.map(\.name), b.map(\.name))
    }

    // after the junk is removed, the kept folder remains kept on the next launch
    func testL6SecondLaunchKeepsKeptFoldersAndJunkIsGone() {
        let keep = folder("recording_keep")
        let junk = folder("recording_junk", files: [], seconds: nil)
        let first = OrphanPolicy.plan(folders: [keep, junk], knownFolderNames: [], now: now)
        XCTAssertEqual(first.count, 2)
        // junk removed from disk; keep stays
        let second = OrphanPolicy.plan(folders: [keep], knownFolderNames: [], now: now)
        XCTAssertEqual(second.map(\.action), [.keepUnfinished])
        XCTAssertEqual(second.map(\.folder.name), ["recording_keep"])
    }

    // a folder that became referenced is no longer unfinished
    func testL7NowReferencedFolderNotCounted() {
        let f = folder("recording_late")
        XCTAssertEqual(OrphanPolicy.unfinishedFolders(folders: [f], knownFolderNames: [], now: now).count, 1)
        XCTAssertTrue(OrphanPolicy.unfinishedFolders(folders: [f], knownFolderNames: ["recording_late"], now: now).isEmpty)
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
