import XCTest
@testable import BoringMeeting

final class UpdateDecisionTests: XCTestCase {
    private let storeURL = URL(string: "https://apps.apple.com/app/id1")!
    private let ghURL = URL(string: "https://github.com/ninilich/boring-meeting/releases/tag/v1.1.0")!

    private var storeNewer: SourceResult { .newer(version: "1.1.0", url: storeURL) }
    private var ghNewer: SourceResult { .newer(version: "1.1.0", url: ghURL) }
    private let none = SourceResult.notNewer

    // MARK: decide

    func testL1AppStoreNewer() {
        XCTAssertEqual(UpdateDecider.decide(appStore: storeNewer, gitHub: none), .appStoreUpdate(version: "1.1.0", url: storeURL))
    }

    func testL2GitHubNewerOnly() {
        XCTAssertEqual(UpdateDecider.decide(appStore: none, gitHub: ghNewer), .gitHubUpdate(version: "1.1.0", url: ghURL))
    }

    func testL3BothNotNewer() {
        XCTAssertEqual(UpdateDecider.decide(appStore: none, gitHub: none), .upToDate(unreachable: nil))
    }

    func testL4AppStoreWinsEvenWhenGitHubHigher() {
        let gh = SourceResult.newer(version: "2.0.0", url: ghURL)
        XCTAssertEqual(UpdateDecider.decide(appStore: storeNewer, gitHub: gh), .appStoreUpdate(version: "1.1.0", url: storeURL))
    }

    func testL5AppStoreFailsGitHubNewer() {
        for f in [UpdateFailure.http(503), .offline, .malformed] {
            XCTAssertEqual(UpdateDecider.decide(appStore: .unavailable(f), gitHub: ghNewer), .gitHubUpdate(version: "1.1.0", url: ghURL))
        }
    }

    func testL6GitHubFailsAppStoreNewer() {
        XCTAssertEqual(UpdateDecider.decide(appStore: storeNewer, gitHub: .unavailable(.rateLimited)), .appStoreUpdate(version: "1.1.0", url: storeURL))
    }

    func testL7PartialUpToDate() {
        XCTAssertEqual(UpdateDecider.decide(appStore: none, gitHub: .unavailable(.rateLimited)), .upToDate(unreachable: .gitHub))
        XCTAssertEqual(UpdateDecider.decide(appStore: .unavailable(.http(500)), gitHub: none), .upToDate(unreachable: .appStore))
    }

    func testAppStoreNewerWithNilURL() {
        XCTAssertEqual(UpdateDecider.decide(appStore: .newer(version: "1.1.0", url: nil), gitHub: none), .appStoreUpdate(version: "1.1.0", url: nil))
    }

    func testBothUnavailablePrecedence() {
        XCTAssertEqual(UpdateDecider.decide(appStore: .unavailable(.offline), gitHub: .unavailable(.offline)), .failed(.offline))
        XCTAssertEqual(UpdateDecider.decide(appStore: .unavailable(.offline), gitHub: .unavailable(.rateLimited)), .failed(.offline))
        XCTAssertEqual(UpdateDecider.decide(appStore: .unavailable(.http(500)), gitHub: .unavailable(.offline)), .failed(.offline))
        XCTAssertEqual(UpdateDecider.decide(appStore: .unavailable(.http(500)), gitHub: .unavailable(.rateLimited)), .failed(.rateLimited))
        XCTAssertEqual(UpdateDecider.decide(appStore: .unavailable(.http(500)), gitHub: .unavailable(.malformed)), .failed(.http(500)))
        XCTAssertEqual(UpdateDecider.decide(appStore: .unavailable(.malformed), gitHub: .unavailable(.http(502))), .failed(.malformed))
    }

    func testFullMatrixClassification() {
        let all: [SourceResult] = [storeNewer, none, .unavailable(.offline)]
        for a in all { for g in all {
            let d = UpdateDecider.decide(appStore: a, gitHub: g)
            if case .newer = a {
                guard case .appStoreUpdate = d else { XCTFail("\(a) \(g) -> \(d)"); continue }
            } else if case .newer = g {
                guard case .gitHubUpdate = d else { XCTFail("\(a) \(g) -> \(d)"); continue }
            } else if a == none && g == none {
                XCTAssertEqual(d, .upToDate(unreachable: nil))
            } else if a == none {
                XCTAssertEqual(d, .upToDate(unreachable: .gitHub))
            } else if g == none {
                XCTAssertEqual(d, .upToDate(unreachable: .appStore))
            } else {
                XCTAssertEqual(d, .failed(.offline))
            }
        }}
    }

    func testDecideIsIdempotent() {
        XCTAssertEqual(UpdateDecider.decide(appStore: none, gitHub: ghNewer), UpdateDecider.decide(appStore: none, gitHub: ghNewer))
    }

    // MARK: stamp

    func testShouldStampCheckDate() {
        XCTAssertTrue(UpdateDecider.shouldStampCheckDate(.appStoreUpdate(version: "1.1.0", url: nil)))
        XCTAssertTrue(UpdateDecider.shouldStampCheckDate(.appStoreUpdate(version: "1.1.0", url: storeURL)))
        XCTAssertTrue(UpdateDecider.shouldStampCheckDate(.gitHubUpdate(version: "1.1.0", url: ghURL)))
        XCTAssertTrue(UpdateDecider.shouldStampCheckDate(.upToDate(unreachable: nil)))
        XCTAssertFalse(UpdateDecider.shouldStampCheckDate(.upToDate(unreachable: .gitHub)))
        XCTAssertFalse(UpdateDecider.shouldStampCheckDate(.upToDate(unreachable: .appStore)))
        XCTAssertFalse(UpdateDecider.shouldStampCheckDate(.failed(.offline)))
        XCTAssertFalse(UpdateDecider.shouldStampCheckDate(.failed(.rateLimited)))
        XCTAssertFalse(UpdateDecider.shouldStampCheckDate(.failed(.http(500))))
        XCTAssertFalse(UpdateDecider.shouldStampCheckDate(.failed(.malformed)))
        XCTAssertFalse(UpdateDecider.shouldStampCheckDate(.failed(.other("x"))))
    }

    // MARK: evaluate (App Store)

    func testEvaluateAppStore() {
        XCTAssertEqual(UpdateDecider.evaluate(appStoreVersion: "1.1.0", trackURL: storeURL, current: "1.0.0"), .newer(version: "1.1.0", url: storeURL))
        XCTAssertEqual(UpdateDecider.evaluate(appStoreVersion: "1.0.0", trackURL: storeURL, current: "1.0.0"), .notNewer)
        XCTAssertEqual(UpdateDecider.evaluate(appStoreVersion: "1.0", trackURL: storeURL, current: "1.0.0"), .notNewer)
        XCTAssertEqual(UpdateDecider.evaluate(appStoreVersion: "0.9.0", trackURL: storeURL, current: "1.0.0"), .notNewer)
        XCTAssertEqual(UpdateDecider.evaluate(appStoreVersion: "1.1.0", trackURL: nil, current: "1.0.0"), .newer(version: "1.1.0", url: nil))
    }

    func testEvaluateAppStoreEmptyOrBlankVersionMalformed() {
        for v in ["", "   ", "\n"] {
            XCTAssertEqual(UpdateDecider.evaluate(appStoreVersion: v, trackURL: storeURL, current: "1.0.0"), .unavailable(.malformed), "'\(v)'")
        }
    }

    func testHTTPPlusRateLimitedGivesRateLimitedText() {
        let d = UpdateDecider.decide(appStore: .unavailable(.http(500)), gitHub: .unavailable(.rateLimited))
        XCTAssertEqual(d, .failed(.rateLimited))
        XCTAssertEqual(UpdateMessages.text(for: d), UpdateMessages.temporarilyUnavailable)
    }

    // MARK: classify(error:)

    func testClassifyOfflineErrors() {
        let codes: [URLError.Code] = [.notConnectedToInternet, .networkConnectionLost, .timedOut,
                                      .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed]
        for c in codes {
            XCTAssertEqual(UpdateDecider.classify(error: URLError(c)), .offline, "\(c)")
        }
    }

    func testClassifyOtherError() {
        struct E: LocalizedError { var errorDescription: String? { "boom" } }
        XCTAssertEqual(UpdateDecider.classify(error: E()), .other("boom"))
    }

    // MARK: classify(status:)

    func testClassifyStatus() {
        XCTAssertNil(UpdateDecider.classify(status: 200, headers: [:]))
        XCTAssertNil(UpdateDecider.classify(status: 204, headers: [:]))
        XCTAssertEqual(UpdateDecider.classify(status: 403, headers: ["x-ratelimit-remaining": "0"]), .rateLimited)
        XCTAssertEqual(UpdateDecider.classify(status: 403, headers: ["x-ratelimit-remaining": "12"]), .http(403))
        XCTAssertEqual(UpdateDecider.classify(status: 403, headers: [:]), .http(403))
        XCTAssertEqual(UpdateDecider.classify(status: 429, headers: [:]), .rateLimited)
        XCTAssertEqual(UpdateDecider.classify(status: 500, headers: [:]), .http(500))
        XCTAssertEqual(UpdateDecider.classify(status: 503, headers: ["x-ratelimit-remaining": "0"]), .http(503))
    }
}
