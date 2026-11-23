import XCTest
@testable import BoringMeeting

// Assumed API (spec does not name it; see report):
// API per developer report: init(defaults:session:now:currentVersion:bundleIdentifier:), async check methods.
// "Newer" is 99.0.0 and "older" is 0.0.1 so the host bundle version does not matter.

/// Thread-safe stub state shared with the URLProtocol (which runs on a background thread).
private final class StubState: @unchecked Sendable {
    typealias Reply = Result<(Int, [String: String], Data), Error>
    private let lock = NSLock()
    private var _requests: [URLRequest] = []
    private var _itunes: Reply = .success((200, [:], Data()))
    private var _github: Reply = .success((404, [:], Data()))
    private var _gate: DispatchSemaphore?

    var requests: [URLRequest] { lock.lock(); defer { lock.unlock() }; return _requests }
    func count(host: String) -> Int { requests.filter { $0.url?.host == host }.count }

    func configure(itunes: Reply, github: Reply, gate: DispatchSemaphore? = nil) {
        lock.lock(); defer { lock.unlock() }
        _itunes = itunes; _github = github; _gate = gate; _requests = []
    }
    func setGate(_ g: DispatchSemaphore?) { lock.lock(); _gate = g; lock.unlock() }

    func handle(_ request: URLRequest) -> (Reply, DispatchSemaphore?) {
        lock.lock(); defer { lock.unlock() }
        _requests.append(request)
        return (request.url?.host == "api.github.com" ? _github : _itunes, _gate)
    }
}

private final class StubProtocol: URLProtocol {
    static let state = StubState()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let (reply, gate) = Self.state.handle(request)
        // Gate is waited on off the protocol thread (blocking it would serialize both requests).
        // Bounded wait so a missing implementation guard fails the test instead of hanging.
        guard let gate else { deliver(reply); return }
        DispatchQueue.global().async { [self] in
            _ = gate.wait(timeout: .now() + 5)
            deliver(reply)
        }
    }

    private func deliver(_ reply: StubState.Reply) {
        switch reply {
        case .failure(let error):
            client?.urlProtocol(self, didFailWithError: error)
        case .success(let (status, headers, data)):
            let resp = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

@MainActor
final class UpdateCheckerServiceTests: XCTestCase {
    private let lastCheckKey = "lastAutomaticAppStoreUpdateCheckAt"
    private let knownKey = "knownAvailableAppStoreUpdate"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private var suite = ""
    private var defaults: UserDefaults!
    private var session: URLSession!
    private var clock: Date!
    private var state: StubState { StubProtocol.state }

    override func setUp() {
        super.setUp()
        suite = "UpdateCheckerServiceTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        session = URLSession(configuration: cfg)
        clock = t0
        state.configure(itunes: Self.itunesEmpty, github: Self.status(404))
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        state.configure(itunes: Self.itunesEmpty, github: Self.status(404))
        super.tearDown()
    }

    // MARK: fixtures

    private static func itunes(_ version: String) -> StubState.Reply {
        let json = #"{"resultCount":1,"results":[{"version":"\#(version)","trackViewUrl":"https://apps.apple.com/app/id1"}]}"#
        return .success((200, [:], Data(json.utf8)))
    }
    private static let itunesEmpty: StubState.Reply = .success((200, [:], Data(#"{"resultCount":0,"results":[]}"#.utf8)))
    private static func github(_ tag: String) -> StubState.Reply {
        let json = #"{"tag_name":"\#(tag)","html_url":"https://github.com/ninilich/boring-meeting/releases/tag/\#(tag)","draft":false,"prerelease":false}"#
        return .success((200, [:], Data(json.utf8)))
    }
    private static func status(_ code: Int, headers: [String: String] = [:], body: String = "{}") -> StubState.Reply {
        .success((code, headers, Data(body.utf8)))
    }
    private static let offline: StubState.Reply = .failure(URLError(.notConnectedToInternet))

    private func makeService() -> UpdateCheckerService {
        UpdateCheckerService(defaults: defaults, session: session, now: { [unowned self] in self.clock },
                             currentVersion: { "1.0.0" }, bundleIdentifier: { "com.example.test" })
    }
    private func stamped() -> Date? { defaults.object(forKey: lastCheckKey) as? Date }

    private func waitUntil(_ what: String, timeout: TimeInterval = 4, _ cond: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !cond() && Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(cond(), "timed out waiting for \(what)")
    }

    private func storedDict() throws -> [String: Any] {
        let data = try XCTUnwrap(defaults.data(forKey: knownKey))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: L1-L6 combine

    func testL1AppStoreNewerUsesAppStore() async throws {
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.github("v1.0.0"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .updateAvailable("99.0.0"))
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0")
        XCTAssertEqual(s.knownUpdateURL?.absoluteString, "https://apps.apple.com/app/id1")
        XCTAssertEqual(state.count(host: "itunes.apple.com"), 1)
        XCTAssertEqual(state.count(host: "api.github.com"), 1)
    }

    func testL2GitHubOnlyNewerPersistsSourceAndSurvivesReinit() async throws {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v99.0.0"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .updateAvailable("99.0.0"))
        XCTAssertEqual(s.knownUpdateURL?.host, "github.com")
        XCTAssertEqual(try storedDict()["source"] as? String, "gitHub")
        let again = makeService()
        XCTAssertEqual(again.knownUpdateVersion, "99.0.0")
        XCTAssertEqual(again.knownUpdateURL?.host, "github.com")
    }

    func testL3BothCurrentUpToDateStamps() async {
        state.configure(itunes: Self.itunes("1.0.0"), github: Self.github("v1.0.0"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDate)
        XCTAssertNil(s.knownUpdateVersion)
        XCTAssertEqual(stamped(), t0)
    }

    func testL4BothNewerAppStoreWins() async {
        state.configure(itunes: Self.itunes("50.0.0"), github: Self.github("v99.0.0"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.knownUpdateVersion, "50.0.0")
        XCTAssertEqual(s.knownUpdateURL?.host, "apps.apple.com")
    }

    func testL5AppStoreFailsGitHubNewer() async {
        for itunesFailure in [Self.status(500), Self.offline] {
            defaults.removePersistentDomain(forName: suite)
            state.configure(itunes: itunesFailure, github: Self.github("v99.0.0"))
            let s = makeService()
            await s.checkForUpdatesManually()
            XCTAssertEqual(s.manualCheckState, .updateAvailable("99.0.0"))
            XCTAssertEqual(stamped(), t0)
        }
    }

    func testL6GitHubRateLimitedAppStoreNewer() async {
        state.configure(itunes: Self.itunes("99.0.0"),
                        github: Self.status(403, headers: ["x-ratelimit-remaining": "0"]))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .updateAvailable("99.0.0"))
        XCTAssertEqual(s.knownUpdateURL?.host, "apps.apple.com")
    }

    // MARK: L7 partial, L8 offline regression

    func testL7PartialUpToDateDoesNotStamp() async {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.status(500))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDatePartial(.gitHub))
        XCTAssertNil(stamped())
    }

    func testL8OfflineAtLaunchNoUINoStampAndRetriesImmediately() async {
        state.configure(itunes: Self.offline, github: Self.offline)
        let s = makeService()
        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
        XCTAssertEqual(s.manualCheckState, .idle)
        XCTAssertNil(stamped())
        XCTAssertNil(s.knownUpdateVersion)
        let first = state.requests.count
        XCTAssertEqual(first, 2)
        // "Next launch": new service, same defaults, same instant.
        let relaunch = makeService()
        await relaunch.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
        XCTAssertEqual(state.requests.count, first + 2)
    }

    func testL9ManualOfflineText() async {
        state.configure(itunes: Self.offline, github: Self.offline)
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .failed("No internet connection. Try again later."))
        XCTAssertNil(stamped())
    }

    // MARK: failure shapes

    func testEmptyITunesResultsIsNotAnError() async {
        state.configure(itunes: Self.itunesEmpty, github: Self.github("v0.0.1"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDate)
        XCTAssertEqual(stamped(), t0)
    }

    func testGitHub404IsNotNewer() async {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.status(404))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDate)
        XCTAssertEqual(stamped(), t0)
    }

    func testRateLimit403And429AreFailedSourceWithoutRetry() async {
        let cases: [StubState.Reply] = [
            Self.status(403, headers: ["x-ratelimit-remaining": "0"]),
            Self.status(429),
        ]
        for rl in cases {
            defaults.removePersistentDomain(forName: suite)
            state.configure(itunes: Self.itunes("0.0.1"), github: rl)
            let s = makeService()
            await s.checkForUpdatesManually()
            XCTAssertEqual(s.manualCheckState, .upToDatePartial(.gitHub))
            XCTAssertEqual(state.count(host: "api.github.com"), 1, "no in-process retry")
            XCTAssertNil(stamped())
        }
    }

    func testBothFailRateLimitAndHTTPShowsGenericRetryText() async {
        state.configure(itunes: Self.status(500),
                        github: Self.status(403, headers: ["x-ratelimit-remaining": "0"]))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .failed("Couldn't check for updates right now. Try again later."))
    }

    func testMalformedJSONIsUnavailableAndNotStamped() async {
        state.configure(itunes: Self.status(200, body: "<html>captive portal</html>"),
                        github: Self.status(200, body: "not json"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .failed("Couldn't check for updates. Try again later."))
        XCTAssertNil(stamped())
    }

    func testMalformedITunesWithGitHubOkIsPartialNotAppNotFound() async {
        state.configure(itunes: Self.status(200, body: "garbage"), github: Self.github("v0.0.1"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDatePartial(.appStore))
        XCTAssertNil(stamped())
    }

    func testEmptyBodiesDoNotCrash() async {
        state.configure(itunes: Self.status(200, body: ""), github: Self.status(200, body: ""))
        let s = makeService()
        await s.checkForUpdatesManually()
        if case .failed = s.manualCheckState {} else { XCTFail("expected failed, got \(s.manualCheckState)") }
    }

    func testGitHubJunkTagAndPrereleaseIgnored() async {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("nightly"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDatePartial(.gitHub))

        let pre = #"{"tag_name":"v99.0.0","html_url":"https://github.com/ninilich/boring-meeting/releases/tag/v99.0.0","prerelease":true}"#
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.status(200, body: pre))
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDate)
        XCTAssertNil(s.knownUpdateVersion)
    }

    // MARK: background

    func testBackgroundCheckNeverSurfacesFailuresOrPartial() async {
        let failures: [(StubState.Reply, StubState.Reply)] = [
            (Self.offline, Self.offline),
            (Self.status(500), Self.status(403, headers: ["x-ratelimit-remaining": "0"])),
            (Self.itunes("0.0.1"), Self.status(500)),
            (Self.status(200, body: "x"), Self.status(200, body: "y")),
        ]
        for (a, g) in failures {
            state.configure(itunes: a, github: g)
            let s = makeService()
            await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
            XCTAssertEqual(s.manualCheckState, .idle)
        }
    }

    func testBackgroundFindsUpdateWithoutTouchingManualState() async {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v99.0.0"))
        let s = makeService()
        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
        XCTAssertEqual(s.manualCheckState, .idle)
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0")
        XCTAssertEqual(stamped(), t0)
    }

    // MARK: L10-L12

    func testL10KnownUpdateClearedWhenCurrentCatchesUp() async throws {
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.status(404))
        await makeService().checkForUpdatesManually()
        var dict = try storedDict()
        dict["version"] = "0.0.1" // simulate: user now runs >= this version
        defaults.set(try JSONSerialization.data(withJSONObject: dict), forKey: knownKey)
        XCTAssertNil(makeService().knownUpdateVersion)
    }

    func testL11LegacyKnownUpdateWithoutSourceDecodesAsAppStore() async throws {
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.status(404))
        await makeService().checkForUpdatesManually()
        var dict = try storedDict()
        dict.removeValue(forKey: "source")
        defaults.set(try JSONSerialization.data(withJSONObject: dict), forKey: knownKey)
        let legacy = makeService()
        XCTAssertEqual(legacy.knownUpdateVersion, "99.0.0")
        XCTAssertEqual(legacy.knownUpdateURL?.host, "apps.apple.com")
    }

    func testCorruptStoredKnownUpdateIsIgnored() {
        defaults.set(Data("{not json".utf8), forKey: knownKey)
        XCTAssertNil(makeService().knownUpdateVersion)
    }

    func testL12DisabledSkipsAndIntervalRespected() async {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v0.0.1"))
        let s = makeService()
        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: false, intervalDays: 3)
        XCTAssertEqual(state.requests.count, 0)

        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
        XCTAssertEqual(state.requests.count, 2)
        XCTAssertEqual(stamped(), t0)

        clock = t0.addingTimeInterval(86_400) // 1 day later
        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
        XCTAssertEqual(state.requests.count, 2, "interval not elapsed")

        clock = t0.addingTimeInterval(4 * 86_400)
        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
        XCTAssertEqual(state.requests.count, 4)
        XCTAssertEqual(stamped(), clock)
    }

    func testL12SkippedWhenKnownUpdateExists() async {
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.status(404))
        let s = makeService()
        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
        XCTAssertNotNil(s.knownUpdateVersion)
        let n = state.requests.count
        clock = t0.addingTimeInterval(30 * 86_400)
        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 3)
        XCTAssertEqual(state.requests.count, n)
    }

    // MARK: idempotency

    func testRepeatedManualChecksAreStable() async {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v99.0.0"))
        let s = makeService()
        await s.checkForUpdatesManually()
        let first = s.manualCheckState
        await s.checkForUpdatesManually()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, first)
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0")
    }

    func testMissingBundleIdSkipsAppStoreStillRunsGitHub() async {
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.github("v99.0.0"))
        let s = UpdateCheckerService(defaults: defaults, session: session, now: { [unowned self] in self.clock },
                                     currentVersion: { "1.0.0" }, bundleIdentifier: { nil })
        await s.checkForUpdatesManually()
        XCTAssertEqual(state.count(host: "itunes.apple.com"), 0)
        XCTAssertEqual(state.count(host: "api.github.com"), 1)
        XCTAssertEqual(s.knownUpdateURL?.host, "github.com")
        XCTAssertEqual(stamped(), t0, "GitHub newer is conclusive and stamps")
    }

    func testMissingBundleIdWithGitHubUpToDateDoesNotStamp() async {
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.github("v0.0.1"))
        let s = UpdateCheckerService(defaults: defaults, session: session, now: { [unowned self] in self.clock },
                                     currentVersion: { "1.0.0" }, bundleIdentifier: { nil })
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDatePartial(.appStore))
        XCTAssertEqual(UpdateMessages.text(for: .upToDate(unreachable: .appStore)), UpdateMessages.upToDateAppStoreUnreachable)
        XCTAssertNil(stamped())
    }

    // MARK: manual check with a stored known update always re-checks

    /// Seeds a known App Store update 99.0.0 via a first manual check, then reconfigures the stub.
    private func seededService() async -> UpdateCheckerService {
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.status(404))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0")
        return s
    }

    func testManualWithKnownUpdateStillMakesBothRequests() async {
        let s = await seededService()
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.status(404))
        await s.checkForUpdatesManually()
        XCTAssertEqual(state.count(host: "itunes.apple.com"), 1)
        XCTAssertEqual(state.count(host: "api.github.com"), 1)
        XCTAssertEqual(s.manualCheckState, .updateAvailable("99.0.0"))
    }

    func testManualKnownUpdateReplacedByFresherFoundUpdate() async {
        let s = await seededService()
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v120.0.0"))
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .updateAvailable("120.0.0"))
        XCTAssertEqual(s.knownUpdateVersion, "120.0.0")
        XCTAssertEqual(s.knownUpdateURL?.host, "github.com")
        XCTAssertEqual(try? storedDict()["version"] as? String, "120.0.0")
    }

    func testManualKnownUpdateClearedWhenFullyUpToDate() async {
        let s = await seededService()
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v0.0.1"))
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDate)
        XCTAssertNil(s.knownUpdateVersion)
        XCTAssertNil(s.knownUpdateURL)
        XCTAssertNil(defaults.data(forKey: knownKey), "cleared update must not persist")
        XCTAssertNil(makeService().knownUpdateVersion)
    }

    func testManualStoredGitHubUpdateDisappearsWhenGitHubNothingNewerAndAppStoreConclusive() async {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v99.0.0"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.knownUpdateURL?.host, "github.com")
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.status(404))
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDate)
        XCTAssertNil(s.knownUpdateVersion)
        XCTAssertNil(s.knownUpdateURL)
    }

    func testManualKnownUpdateKeptOnPartialResult() async {
        let s = await seededService()
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.status(500))
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .upToDatePartial(.gitHub))
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0")
        XCTAssertEqual(s.knownUpdateURL?.host, "apps.apple.com")
        XCTAssertEqual(makeService().knownUpdateVersion, "99.0.0")
    }

    func testManualKnownUpdateKeptOnFailure() async {
        let s = await seededService()
        state.configure(itunes: Self.offline, github: Self.offline)
        await s.checkForUpdatesManually()
        XCTAssertEqual(s.manualCheckState, .failed("No internet connection. Try again later."))
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0")
        XCTAssertEqual(s.knownUpdateURL?.host, "apps.apple.com")
    }

    func testManualKnownUpdateUntouchedByCancellation() async {
        let s = await seededService()
        let gate = DispatchSemaphore(value: 0)
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v0.0.1"), gate: gate)
        let task = Task { await s.checkForUpdatesManually() }
        await waitUntil("requests start") { state.requests.count == 2 }
        task.cancel()
        gate.signal(); gate.signal()
        await task.value
        XCTAssertEqual(s.manualCheckState, .idle)
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0")
    }

    func testManualKnownUpdateUntouchedByStaleGeneration() async {
        let s = await seededService()
        let gate = DispatchSemaphore(value: 0)
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v0.0.1"), gate: gate)
        let task = Task { await s.checkForUpdatesManually() }
        await waitUntil("requests start") { state.requests.count == 2 }
        s.resetManualCheckState()
        gate.signal(); gate.signal()
        await task.value
        XCTAssertEqual(s.manualCheckState, .idle)
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0", "stale up-to-date must not clear the known update")
    }

    // MARK: request shape

    func testRequestProperties() async throws {
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v0.0.1"))
        await makeService().checkForUpdatesManually()
        let gh = try XCTUnwrap(state.requests.first { $0.url?.host == "api.github.com" })
        XCTAssertEqual(gh.url?.absoluteString, "https://api.github.com/repos/ninilich/boring-meeting/releases/latest")
        XCTAssertEqual(gh.value(forHTTPHeaderField: "User-Agent"), "BoringMeeting-UpdateCheck")
        XCTAssertNil(gh.value(forHTTPHeaderField: "Authorization"))
        XCTAssertNil(gh.value(forHTTPHeaderField: "Cookie"))
        XCTAssertEqual(gh.httpMethod ?? "GET", "GET")
        let it = try XCTUnwrap(state.requests.first { $0.url?.host == "itunes.apple.com" })
        let items = URLComponents(url: it.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.map(\.name), ["bundleId"])
    }

    func testOneSourceFailingDoesNotCancelTheOther() async {
        state.configure(itunes: Self.offline, github: Self.github("v99.0.0"))
        let s = makeService()
        await s.checkForUpdatesManually()
        XCTAssertEqual(state.count(host: "api.github.com"), 1)
        XCTAssertEqual(state.count(host: "itunes.apple.com"), 1)
        XCTAssertEqual(s.knownUpdateVersion, "99.0.0")
    }

    // MARK: cancellation, late completion, single-flight

    func testCancelledManualCheckLeavesIdleAndNoStamp() async {
        let gate = DispatchSemaphore(value: 0)
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v0.0.1"), gate: gate)
        let s = makeService()
        let task = Task { await s.checkForUpdatesManually() }
        await waitUntil("requests start") { state.requests.count == 2 }
        task.cancel()
        gate.signal(); gate.signal()
        await task.value
        XCTAssertEqual(s.manualCheckState, .idle)
        XCTAssertNil(stamped())
        XCTAssertNil(s.knownUpdateVersion)
    }

    func testLateCompletionAfterResetDoesNotOverwriteStateOrStamp() async {
        let gate = DispatchSemaphore(value: 0)
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.github("v99.0.0"), gate: gate)
        let s = makeService()
        let task = Task { await s.checkForUpdatesManually() }
        await waitUntil("requests start") { state.requests.count == 2 }
        XCTAssertEqual(s.manualCheckState, .checking)
        s.resetManualCheckState()
        XCTAssertEqual(s.manualCheckState, .idle)
        gate.signal(); gate.signal()
        await task.value
        XCTAssertEqual(s.manualCheckState, .idle, "stale generation must be dropped")
        XCTAssertNil(stamped())
    }

    func testSecondCallWhileCheckingJoinsWithoutDuplicateRequests() async {
        let gate = DispatchSemaphore(value: 0)
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v0.0.1"), gate: gate)
        let s = makeService()
        let first = Task { await s.checkForUpdatesManually() }
        await waitUntil("requests start") { state.requests.count == 2 }
        let second = Task { await s.checkForUpdatesManually() }
        await s.checkForUpdatesIfNeeded(automaticChecksEnabled: true, intervalDays: 0) // returns immediately
        XCTAssertEqual(state.requests.count, 2, "single-flight")
        gate.signal(); gate.signal()
        await first.value
        await second.value
        XCTAssertEqual(s.manualCheckState, .upToDate)
        XCTAssertEqual(state.requests.count, 2)
    }

    func testOldCheckFinishingAfterResetAndNewCheckIsDropped() async {
        let oldGate = DispatchSemaphore(value: 0)
        state.configure(itunes: Self.itunes("99.0.0"), github: Self.github("v99.0.0"), gate: oldGate)
        let s = makeService()
        let old = Task { await s.checkForUpdatesManually() }
        await waitUntil("old requests start") { state.requests.count == 2 }
        s.resetManualCheckState()
        XCTAssertEqual(s.manualCheckState, .idle)

        // New check: different outcome (GitHub 50.0.0), gated separately. configure() resets recorded requests.
        let newGate = DispatchSemaphore(value: 0)
        state.configure(itunes: Self.itunes("0.0.1"), github: Self.github("v50.0.0"), gate: newGate)
        let fresh = Task { await s.checkForUpdatesManually() }
        await waitUntil("new requests start") { state.requests.count == 2 }
        // Late completion of the OLD check first.
        oldGate.signal(); oldGate.signal()
        await old.value
        XCTAssertNil(s.knownUpdateVersion, "stale result must not persist an update")
        XCTAssertNotEqual(s.manualCheckState, .updateAvailable("99.0.0"))
        newGate.signal(); newGate.signal()
        await fresh.value
        XCTAssertEqual(s.manualCheckState, .updateAvailable("50.0.0"), "new check wins")
        XCTAssertEqual(s.knownUpdateVersion, "50.0.0")
        XCTAssertEqual(stamped(), t0)
    }
}
