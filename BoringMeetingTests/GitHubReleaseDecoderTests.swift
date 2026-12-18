import XCTest
@testable import BoringMeeting

final class GitHubReleaseDecoderTests: XCTestCase {
    private let fallback = URL(string: "https://github.com/ninilich/boring-meeting/releases/latest")!

    private func decode(_ json: String) -> Result<GitHubRelease, UpdateFailure> {
        GitHubReleaseDecoder.decode(Data(json.utf8))
    }

    private func release(_ json: String, file: StaticString = #filePath, line: UInt = #line) -> GitHubRelease? {
        switch decode(json) {
        case .success(let r): return r
        case .failure(let f):
            XCTFail("unexpected failure \(f)", file: file, line: line)
            return nil
        }
    }

    private func assertMalformed(_ json: String, file: StaticString = #filePath, line: UInt = #line) {
        guard case .failure(let f) = decode(json) else {
            return XCTFail("expected failure for \(json.prefix(60))", file: file, line: line)
        }
        XCTAssertEqual(f, .malformed, file: file, line: line)
    }

    private let v060 = """
    {"url":"https://api.github.com/repos/ninilich/boring-meeting/releases/1","id":1,
     "tag_name":"v0.6.0","name":"BoringMeeting v0.6.0","draft":false,"prerelease":false,
     "html_url":"https://github.com/ninilich/boring-meeting/releases/tag/v0.6.0",
     "assets":[{"name":"BoringMeeting.dmg"}],"body":"notes"}
    """

    func testRealV060Payload() {
        guard let r = release(v060) else { return }
        XCTAssertEqual(r.version, "0.6.0")
        XCTAssertEqual(r.pageURL.absoluteString, "https://github.com/ninilich/boring-meeting/releases/tag/v0.6.0")
        XCTAssertFalse(r.isDraft)
        XCTAssertFalse(r.isPrerelease)
    }

    func testTagWithoutVPrefix() {
        XCTAssertEqual(release(#"{"tag_name":"1.2.0","html_url":"https://github.com/ninilich/boring-meeting/releases/tag/1.2.0"}"#)?.version, "1.2.0")
    }

    func testShortTagValid() {
        XCTAssertEqual(release(#"{"tag_name":"v1.2"}"#)?.version, "1.2")
    }

    func testDraftFlag() {
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","draft":true,"prerelease":false}"#)?.isDraft, true)
    }

    func testPrereleaseFlag() {
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","draft":false,"prerelease":true}"#)?.isPrerelease, true)
    }

    func testMissingOptionalFieldsDefaultFalse() {
        guard let r = release(#"{"tag_name":"v1.0.0"}"#) else { return }
        XCTAssertFalse(r.isDraft)
        XCTAssertFalse(r.isPrerelease)
        XCTAssertEqual(r.pageURL, fallback)
    }

    func testUnknownKeysIgnored() {
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","foo":{"bar":[1,2,3]},"draft":false,"zzz":null}"#)?.version, "1.0.0")
    }

    func testInvalidTagsMalformed() {
        for tag in ["nightly", "v", "", "latest", "1.2.3.4.5", "v1.0 beta"] {
            assertMalformed(#"{"tag_name":"\#(tag)","html_url":"https://github.com/ninilich/boring-meeting/releases"}"#)
        }
    }

    func testMissingOrNullTagMalformed() {
        assertMalformed("{}")
        assertMalformed(#"{"tag_name":null}"#)
        assertMalformed(#"{"tag_name":123}"#)
    }

    func testNonJSONMalformed() {
        assertMalformed("")
        assertMalformed("<html><body>Captive portal</body></html>")
        assertMalformed("[]")
        assertMalformed("null")
        assertMalformed("{\"tag_name\":")
    }

    func testBinaryGarbageDoesNotCrash() {
        let data = Data((0..<256).map { UInt8($0) })
        if case .success = GitHubReleaseDecoder.decode(data) { XCTFail() }
    }

    func testForeignHostFallsBack() {
        let r = release(#"{"tag_name":"v1.0.0","html_url":"https://evil.example.com/ninilich/boring-meeting/releases/tag/v1.0.0"}"#)
        XCTAssertEqual(r?.pageURL, fallback)
    }

    func testLookalikeHostFallsBack() {
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"https://github.com.evil.com/ninilich/boring-meeting/releases"}"#)?.pageURL, fallback)
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"https://evil.com/?https://github.com/ninilich/boring-meeting/releases"}"#)?.pageURL, fallback)
    }

    func testHTTPSchemeFallsBack() {
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"http://github.com/ninilich/boring-meeting/releases/tag/v1.0.0"}"#)?.pageURL, fallback)
    }

    func testOtherSchemesFallBack() {
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"file:///etc/passwd"}"#)?.pageURL, fallback)
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"javascript:alert(1)"}"#)?.pageURL, fallback)
    }

    func testEmptyOrMissingOrNullURLFallsBack() {
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":""}"#)?.pageURL, fallback)
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0"}"#)?.pageURL, fallback)
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":null}"#)?.pageURL, fallback)
    }

    func testWrongRepoOrPathFallsBack() {
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"https://github.com/someone/else/releases/tag/v1.0.0"}"#)?.pageURL, fallback)
        XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"https://github.com/ninilich/boring-meeting/issues/1"}"#)?.pageURL, fallback)
    }

    func testHugeStringsDoNotCrash() {
        let big = String(repeating: "A", count: 200_000)
        _ = decode(#"{"tag_name":"v\#(big)","html_url":"https://github.com/\#(big)"}"#)
        _ = decode(#"{"tag_name":"v1.0.0","body":"\#(big)"}"#)
        _ = decode(String(repeating: "[", count: 5000))
    }

    func testRepeatedDecodeIsDeterministic() {
        let a = release(v060), b = release(v060)
        XCTAssertEqual(a?.version, b?.version)
        XCTAssertEqual(a?.pageURL, b?.pageURL)
    }

    func testPaddedTagIsTrimmedBeforeValidation() {
        XCTAssertEqual(release(#"{"tag_name":" v1.0.0\n"}"#)?.version, "1.0.0")
    }

    func testSuspiciousURLsFallBack() {
        let bad = [
            "https://github.com:8443/ninilich/boring-meeting/releases",
            "https://user@github.com/ninilich/boring-meeting/releases",
            "https://user:pw@github.com/ninilich/boring-meeting/releases",
            "https://github.com/ninilich/boring-meeting/releases-x",
            "https://github.com/ninilich/boring-meeting/releasesfoo",
            "https://github.com/ninilich/boring-meeting/releases/../../evil/repo",
            "https://github.com/ninilich/boring-meeting/releases/tag/..",
        ]
        for u in bad {
            XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"\#(u)"}"#)?.pageURL, fallback, u)
        }
    }

    func testAcceptedURLs() {
        for u in ["https://github.com/ninilich/boring-meeting/releases",
                  "https://github.com/ninilich/boring-meeting/releases/tag/v1.0.0"] {
            XCTAssertEqual(release(#"{"tag_name":"v1.0.0","html_url":"\#(u)"}"#)?.pageURL.absoluteString, u)
        }
    }

    // MARK: evaluate(gitHub:current:)

    func testEvaluateGitHub() {
        let page = "https://github.com/ninilich/boring-meeting/releases/tag/v1.1.0"
        let newer = release(#"{"tag_name":"v1.1.0","html_url":"\#(page)"}"#)!
        XCTAssertEqual(UpdateDecider.evaluate(gitHub: newer, current: "1.0.0"), .newer(version: "1.1.0", url: URL(string: page)))
        XCTAssertEqual(UpdateDecider.evaluate(gitHub: newer, current: "1.1.0"), .notNewer)
        XCTAssertEqual(UpdateDecider.evaluate(gitHub: newer, current: "2.0.0"), .notNewer)
        let draft = release(#"{"tag_name":"v9.0.0","draft":true}"#)!
        XCTAssertEqual(UpdateDecider.evaluate(gitHub: draft, current: "1.0.0"), .notNewer)
        let pre = release(#"{"tag_name":"v9.0.0","prerelease":true}"#)!
        XCTAssertEqual(UpdateDecider.evaluate(gitHub: pre, current: "1.0.0"), .notNewer)
    }
}
