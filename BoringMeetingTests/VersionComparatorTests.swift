import XCTest
@testable import BoringMeeting

final class VersionComparatorTests: XCTestCase {
    private func cmp(_ a: String, _ b: String) -> ComparisonResult { VersionComparator.compare(a, b) }

    func testPlainVersionsUnchanged() {
        XCTAssertEqual(cmp("1.0.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(cmp("1.10.0", "1.9.0"), .orderedDescending)
        XCTAssertEqual(cmp("0.6.0", "1.0.0"), .orderedAscending)
        XCTAssertEqual(cmp("2.0.0", "1.99.99"), .orderedDescending)
    }

    func testLeadingVIsStripped() {
        XCTAssertEqual(cmp("v1.2.0", "1.2.0"), .orderedSame)
        XCTAssertEqual(cmp("V1.2.0", "1.2.0"), .orderedSame)
        XCTAssertEqual(cmp("v1.2.1", "v1.2.0"), .orderedDescending)
    }

    func testWhitespaceTrimmed() {
        XCTAssertEqual(cmp("  1.2.0\n", "1.2.0"), .orderedSame)
    }

    func testMissingComponentsAreZero() {
        XCTAssertEqual(cmp("1.2", "1.2.0"), .orderedSame)
        XCTAssertEqual(cmp("1", "1.0.0"), .orderedSame)
        XCTAssertEqual(cmp("1.2", "1.2.1"), .orderedAscending)
    }

    func testPreReleaseLowerThanRelease() {
        XCTAssertEqual(cmp("1.2.0-beta.1", "1.2.0"), .orderedAscending)
        XCTAssertEqual(cmp("1.2.0", "1.2.0-beta.1"), .orderedDescending)
        XCTAssertEqual(cmp("1.2.0-rc1", "1.2.0"), .orderedAscending)
    }

    func testPreReleaseOrdering() {
        XCTAssertEqual(cmp("1.2.0-beta.2", "1.2.0-beta.1"), .orderedDescending)
        XCTAssertEqual(cmp("1.2.0-rc.1", "1.2.0-beta.9"), .orderedDescending)
        XCTAssertEqual(cmp("1.2.0-beta.10", "1.2.0-beta.9"), .orderedDescending)
        XCTAssertEqual(cmp("1.2.0-beta", "1.2.0-beta.1"), .orderedAscending)
        XCTAssertEqual(cmp("1.2.0-1", "1.2.0-alpha"), .orderedAscending)
    }

    func testPreReleaseVersusNeighbouringCores() {
        XCTAssertEqual(cmp("1.2.1-beta", "1.2.1"), .orderedAscending)
        XCTAssertEqual(cmp("1.2.1-beta", "1.2.0"), .orderedDescending)
    }

    func testBuildMetadataIgnored() {
        XCTAssertEqual(cmp("1.2.0+build5", "1.2.0"), .orderedSame)
        XCTAssertEqual(cmp("1.2.0+a", "1.2.0+b"), .orderedSame)
        XCTAssertEqual(cmp("1.2.0-beta.1+x", "1.2.0-beta.1"), .orderedSame)
    }

    func testGarbageAndEmptyEqualZero() {
        XCTAssertEqual(cmp("", "0"), .orderedSame)
        XCTAssertEqual(cmp("garbage", "0"), .orderedSame)
        XCTAssertEqual(cmp("", ""), .orderedSame)
        XCTAssertEqual(cmp("nightly", "0.0.1"), .orderedAscending)
        XCTAssertEqual(cmp("1.x.0", "1.0.0"), .orderedSame)
    }

    func testAdversarialDoesNotCrash() {
        let huge = String(repeating: "9", count: 500)
        _ = cmp(huge, "1.0.0")
        _ = cmp("1.\(huge)", "1.0")
        _ = cmp(String(repeating: "1.", count: 1000), "1")
        _ = cmp("---", "+++")
        _ = cmp("v", "V")
        _ = cmp("1..2", "1.2")
        _ = cmp("🙂.1", "1")
        _ = cmp("-", "1")
    }

    func testReflexiveAndAntisymmetricOnTable() {
        let table = ["", "0", "1", "1.2", "1.2.0", "1.2.0-beta.1", "1.2.0-beta.2", "1.2.0-rc.1",
                     "1.2.1-beta", "1.2.1", "1.10.0", "v1.9.0", "2.0.0", "garbage", "1.2.0+m"]
        for a in table {
            XCTAssertEqual(cmp(a, a), .orderedSame, a)
            for b in table {
                let ab = cmp(a, b), ba = cmp(b, a)
                switch ab {
                case .orderedAscending: XCTAssertEqual(ba, .orderedDescending, "\(a) \(b)")
                case .orderedDescending: XCTAssertEqual(ba, .orderedAscending, "\(a) \(b)")
                case .orderedSame: XCTAssertEqual(ba, .orderedSame, "\(a) \(b)")
                }
            }
        }
    }

    func testTransitiveOnTable() {
        let table = ["0", "1.2.0-beta.1", "1.2.0-beta.2", "1.2.0-rc.1", "1.2.0", "1.2.1-beta", "1.2.1", "1.10.0", "2.0.0"]
        for a in table { for b in table { for c in table {
            if cmp(a, b) == .orderedAscending && cmp(b, c) == .orderedAscending {
                XCTAssertEqual(cmp(a, c), .orderedAscending, "\(a) \(b) \(c)")
            }
        }}}
    }

    func testSortingPlainReleases() {
        let sorted = ["1.0.0", "0.6.0", "1.10.0", "1.9.0"].sorted { cmp($0, $1) == .orderedAscending }
        XCTAssertEqual(sorted, ["0.6.0", "1.0.0", "1.9.0", "1.10.0"])
    }

    func testIsValidReleaseVersionAccepts() {
        for t in ["1.2.0", "v1.2.0", "V1.2.0", "v1.2", "1", "1.2.3.4", "1.2.0-rc1", "v1.2.0-beta.1", "1.0.0-a-b"] {
            XCTAssertTrue(VersionComparator.isValidReleaseVersion(t), t)
        }
    }

    func testIsValidReleaseVersionRejects() {
        for t in ["", "v", "nightly", "latest", "1.2.3.4.5", "1..2", "1.2.", "vv1.0", "1.2.0-", "1.2.0-be ta", "release-1.0", "1.2.0+build"] {
            XCTAssertFalse(VersionComparator.isValidReleaseVersion(t), "'\(t)'")
        }
    }

    func testSurroundingWhitespaceInvalidForRelease() {
        for t in ["1.0.0\n", " 1.0.0", "1.0.0 "] {
            XCTAssertFalse(VersionComparator.isValidReleaseVersion(t), "'\(t)'")
        }
    }

    func testOverflowComponentIsGreater() {
        XCTAssertEqual(cmp("99999999999999999999.0.0", "1.0.0"), .orderedDescending)
        XCTAssertEqual(cmp("1.0.0", "99999999999999999999.0.0"), .orderedAscending)
    }
}
