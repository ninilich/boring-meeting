import XCTest
@testable import BoringMeeting

final class UpdateMessagesTests: XCTestCase {
    private let url = URL(string: "https://github.com/ninilich/boring-meeting/releases/tag/v1.1.0")!

    func testExactStrings() {
        XCTAssertEqual(UpdateMessages.checking, "Checking for updates...")
        XCTAssertEqual(UpdateMessages.upToDate, "You're up to date.")
        XCTAssertEqual(UpdateMessages.upToDateAppStoreUnreachable, "You're up to date on open source releases. Couldn't reach the App Store.")
        XCTAssertEqual(UpdateMessages.upToDateOpenSourceUnreachable, "You're up to date on the App Store. Couldn't check open source releases.")
        XCTAssertEqual(UpdateMessages.offline, "No internet connection. Try again later.")
        XCTAssertEqual(UpdateMessages.temporarilyUnavailable, "Couldn't check for updates right now. Try again later.")
        XCTAssertEqual(UpdateMessages.genericFailure, "Couldn't check for updates. Try again later.")
        XCTAssertEqual(UpdateMessages.openInAppStoreButton, "Open in App Store")
        XCTAssertEqual(UpdateMessages.openReleasePageButton, "Open release page")
        XCTAssertEqual(UpdateMessages.openSourceUpdateNote, "If you installed from the App Store, it may appear there later, or not at all.")
        XCTAssertEqual(UpdateMessages.openSourceReleasesLink, "Open source releases")
        XCTAssertEqual(UpdateMessages.openSourceDataNote, "Data and settings are not migrated between App Store and open source builds. To switch, reinstall and keep your own copy of your recordings.")
        XCTAssertEqual(UpdateMessages.generalCaption(intervalDays: 3), "Checks the App Store and open source releases for a newer version every 3 days.")
    }

    func testUpdateFuncs() {
        XCTAssertEqual(UpdateMessages.appStoreUpdate(version: "1.1.0"), "A new version (1.1.0) is available.")
        XCTAssertEqual(UpdateMessages.openSourceUpdate(version: "1.1.0"), "A new open source release (1.1.0) is available.")
    }

    func testTextForDecisions() {
        XCTAssertEqual(UpdateMessages.text(for: .appStoreUpdate(version: "1.1.0", url: nil)), UpdateMessages.appStoreUpdate(version: "1.1.0"))
        XCTAssertEqual(UpdateMessages.text(for: .gitHubUpdate(version: "2.0.0", url: url)), UpdateMessages.openSourceUpdate(version: "2.0.0"))
        XCTAssertEqual(UpdateMessages.text(for: .upToDate(unreachable: nil)), UpdateMessages.upToDate)
        XCTAssertEqual(UpdateMessages.text(for: .upToDate(unreachable: .appStore)), UpdateMessages.upToDateAppStoreUnreachable)
        XCTAssertEqual(UpdateMessages.text(for: .upToDate(unreachable: .gitHub)), UpdateMessages.upToDateOpenSourceUnreachable)
        XCTAssertEqual(UpdateMessages.text(for: .failed(.offline)), UpdateMessages.offline)
        XCTAssertEqual(UpdateMessages.text(for: .failed(.rateLimited)), UpdateMessages.temporarilyUnavailable)
        XCTAssertEqual(UpdateMessages.text(for: .failed(.http(500))), UpdateMessages.genericFailure)
        XCTAssertEqual(UpdateMessages.text(for: .failed(.malformed)), UpdateMessages.genericFailure)
        XCTAssertEqual(UpdateMessages.text(for: .failed(.other("boom"))), UpdateMessages.genericFailure)
    }

    func testFailureDetailsNotLeakedIntoUI() {
        XCTAssertFalse(UpdateMessages.text(for: .failed(.other("secret-detail"))).contains("secret-detail"))
        XCTAssertFalse(UpdateMessages.text(for: .failed(.http(418))).contains("418"))
    }

    func testVersionAppearsInUpdateTexts() {
        for v in ["1.1.0", "9.9.9-beta.1"] {
            XCTAssertTrue(UpdateMessages.text(for: .appStoreUpdate(version: v, url: nil)).contains(v))
            XCTAssertTrue(UpdateMessages.text(for: .gitHubUpdate(version: v, url: url)).contains(v))
        }
    }

    func testNoStringMentionsGitHubAndNoneEmpty() {
        let all = UpdateMessages.allStrings
            + [UpdateMessages.appStoreUpdate(version: "1.2.3"), UpdateMessages.openSourceUpdate(version: "1.2.3")]
        XCTAssertFalse(UpdateMessages.allStrings.isEmpty)
        for s in all {
            XCTAssertFalse(s.isEmpty)
            XCTAssertFalse(s.localizedCaseInsensitiveContains("github"), s)
        }
    }

    func testAllStringsContainsStaticStrings() {
        let all = UpdateMessages.allStrings
        for s in [UpdateMessages.checking, UpdateMessages.upToDate, UpdateMessages.offline,
                  UpdateMessages.openReleasePageButton, UpdateMessages.openSourceDataNote, UpdateMessages.generalCaption(intervalDays: 3)] {
            XCTAssertTrue(all.contains(s), s)
        }
    }

    func testNoStaleCheckingAppStoreWording() {
        XCTAssertFalse(UpdateMessages.checking.contains("Checking App Store"))
    }

    func testTextForAllDecisionsNeverGitHub() {
        let ds: [UpdateDecision] = [.appStoreUpdate(version: "1", url: nil), .gitHubUpdate(version: "1", url: url),
            .upToDate(unreachable: nil), .upToDate(unreachable: .appStore), .upToDate(unreachable: .gitHub),
            .failed(.offline), .failed(.rateLimited), .failed(.http(500)), .failed(.malformed), .failed(.other("x"))]
        for d in ds { XCTAssertFalse(UpdateMessages.text(for: d).localizedCaseInsensitiveContains("github")) }
    }
}
