import Foundation
import Combine

@MainActor
final class UpdateCheckerService: ObservableObject {
    enum ManualCheckState: Equatable {
        case idle
        case checking
        case upToDate
        /// Up to date on one source; the payload is the source that could not be reached.
        case upToDatePartial(UpdateSource)
        case updateAvailable(String)
        case failed(String)
    }

    struct KnownUpdate: Codable, Equatable {
        let version: String
        let appStoreURLString: String
        let detectedAt: Date
        let source: UpdateSource

        init(version: String, appStoreURLString: String, detectedAt: Date, source: UpdateSource = .appStore) {
            self.version = version
            self.appStoreURLString = appStoreURLString
            self.detectedAt = detectedAt
            self.source = source
        }

        // Data stored before the open source source existed has no `source` key: App Store.
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(String.self, forKey: .version)
            appStoreURLString = try container.decode(String.self, forKey: .appStoreURLString)
            detectedAt = try container.decode(Date.self, forKey: .detectedAt)
            source = try container.decodeIfPresent(UpdateSource.self, forKey: .source) ?? .appStore
        }
    }

    private enum Keys {
        static let knownUpdate = "knownAvailableAppStoreUpdate"
        static let lastAutomaticCheckAt = "lastAutomaticAppStoreUpdateCheckAt"
    }

    @Published private(set) var knownUpdate: KnownUpdate?
    @Published private(set) var manualCheckState: ManualCheckState = .idle

    private let defaults: UserDefaults
    private let session: URLSession
    private let now: () -> Date
    private let currentVersionProvider: () -> String
    private let bundleIdentifierProvider: () -> String?

    /// Incremented when a check starts and when a running manual check is reset.
    /// A finished check whose id is no longer current is dropped without side effects.
    private var generation = 0
    private var inFlight: (generation: Int, task: Task<UpdateDecision?, Never>)?

    init(
        defaults: UserDefaults = .standard,
        session: URLSession = UpdateCheckerService.makeDefaultSession(),
        now: @escaping () -> Date = Date.init,
        currentVersion: @escaping () -> String = UpdateCheckerService.bundleVersion,
        bundleIdentifier: @escaping () -> String? = { Bundle.main.bundleIdentifier }
    ) {
        self.defaults = defaults
        self.session = session
        self.now = now
        self.currentVersionProvider = currentVersion
        self.bundleIdentifierProvider = bundleIdentifier
        loadKnownUpdateFromDefaults()
        clearKnownUpdateIfCurrentVersionCatchesUp()
    }

    var hasKnownUpdate: Bool {
        knownUpdate != nil
    }

    var knownUpdateURL: URL? {
        guard let urlString = knownUpdate?.appStoreURLString, !urlString.isEmpty else {
            return nil
        }
        return URL(string: urlString)
    }

    var knownUpdateVersion: String? {
        knownUpdate?.version
    }

    var knownUpdateSource: UpdateSource? {
        knownUpdate?.source
    }

    func checkForUpdatesIfNeeded(automaticChecksEnabled: Bool, intervalDays: Int) async {
        clearKnownUpdateIfCurrentVersionCatchesUp()

        guard automaticChecksEnabled else { return }
        guard knownUpdate == nil else { return }
        guard inFlight == nil else { return }
        guard shouldPerformAutomaticCheck(intervalDays: intervalDays) else { return }

        let run = startOrJoinCheck()
        _ = await withTaskCancellationHandler {
            await run.task.value
        } onCancel: {
            run.task.cancel()
        }
    }

    func checkForUpdatesManually() async {
        clearKnownUpdateIfCurrentVersionCatchesUp()

        if let knownUpdate {
            manualCheckState = .updateAvailable(knownUpdate.version)
            return
        }

        manualCheckState = .checking

        // Joins a check that is already running (single-flight) instead of starting a second one.
        let run = startOrJoinCheck()
        let decision = await withTaskCancellationHandler {
            await run.task.value
        } onCancel: {
            run.task.cancel()
        }

        guard generation == run.generation else { return }
        guard let decision else {
            manualCheckState = .idle
            return
        }
        manualCheckState = Self.manualState(for: decision)
    }

    func resetManualCheckState() {
        if manualCheckState == .checking {
            // Drop the running check: its result must not touch state or the check date.
            generation += 1
            inFlight?.task.cancel()
            inFlight = nil
        }
        manualCheckState = .idle
    }

    // MARK: - Check flow

    private func startOrJoinCheck() -> (generation: Int, task: Task<UpdateDecision?, Never>) {
        if let inFlight { return inFlight }

        generation += 1
        let gen = generation
        let session = self.session
        let current = currentVersionProvider()
        let bundleID = bundleIdentifierProvider()

        let task = Task { [weak self] () -> UpdateDecision? in
            let decision = await Self.fetchDecision(session: session, current: current, bundleID: bundleID)
            guard let self, self.generation == gen else { return nil }
            guard let decision, !Task.isCancelled else {
                self.inFlight = nil
                return nil
            }
            self.apply(decision)
            self.inFlight = nil
            return decision
        }
        let run = (generation: gen, task: task)
        inFlight = run
        return run
    }

    private func apply(_ decision: UpdateDecision) {
        switch decision {
        case let .appStoreUpdate(version, url):
            setKnownUpdate(version: version, url: url, source: .appStore)
        case let .gitHubUpdate(version, url):
            setKnownUpdate(version: version, url: url, source: .gitHub)
        case .upToDate:
            clearKnownUpdate()
        case .failed(let failure):
            NSLog("BoringMeeting: update check failed: \(failure)")
        }

        if UpdateDecider.shouldStampCheckDate(decision) {
            defaults.set(now(), forKey: Keys.lastAutomaticCheckAt)
        }
    }

    private func setKnownUpdate(version: String, url: URL?, source: UpdateSource) {
        let known = KnownUpdate(
            version: version,
            appStoreURLString: url?.absoluteString ?? "",
            detectedAt: now(),
            source: source
        )
        knownUpdate = known
        saveKnownUpdateToDefaults(known)
    }

    private static func manualState(for decision: UpdateDecision) -> ManualCheckState {
        switch decision {
        case let .appStoreUpdate(version, _), let .gitHubUpdate(version, _):
            return .updateAvailable(version)
        case .upToDate(let unreachable):
            if let unreachable { return .upToDatePartial(unreachable) }
            return .upToDate
        case .failed:
            return .failed(UpdateMessages.text(for: decision))
        }
    }

    // MARK: - Fetching (off the main actor)

    nonisolated static func makeDefaultSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 15
        return URLSession(configuration: configuration)
    }

    nonisolated static func bundleVersion() -> String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    nonisolated static func gitHubRequest() -> URLRequest {
        var request = URLRequest(url: UpdateEndpoints.latestReleaseAPIURL)
        request.httpMethod = "GET"
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue(UpdateEndpoints.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpShouldHandleCookies = false
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 15
        return request
    }

    nonisolated static func appStoreLookupURL(bundleID: String) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")
        components?.queryItems = [URLQueryItem(name: "bundleId", value: bundleID)]
        return components?.url
    }

    /// nil means the check was cancelled (no result).
    private nonisolated static func fetchDecision(
        session: URLSession,
        current: String,
        bundleID: String?
    ) async -> UpdateDecision? {
        async let appStore = fetchAppStore(session: session, current: current, bundleID: bundleID)
        async let gitHub = fetchGitHub(session: session, current: current)
        let appStoreResult = await appStore
        let gitHubResult = await gitHub

        guard !Task.isCancelled, let appStoreResult, let gitHubResult else { return nil }
        return UpdateDecider.decide(appStore: appStoreResult, gitHub: gitHubResult)
    }

    private nonisolated static func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled
            || error is CancellationError
            || (error as? URLError)?.code == .cancelled
    }

    private nonisolated static func headers(of response: HTTPURLResponse) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in response.allHeaderFields {
            if let key = key as? String, let value = value as? String {
                result[key] = value
            }
        }
        return result
    }

    private nonisolated static func fetchAppStore(
        session: URLSession,
        current: String,
        bundleID: String?
    ) async -> SourceResult? {
        guard let bundleID, !bundleID.isEmpty,
              let url = appStoreLookupURL(bundleID: bundleID) else {
            return .unavailable(.other("Missing bundle identifier"))
        }

        do {
            let (data, response) = try await session.data(from: url)
            // Cancellation is checked before classification.
            if Task.isCancelled { return nil }

            guard let http = response as? HTTPURLResponse else { return .unavailable(.malformed) }
            if let failure = UpdateDecider.classify(status: http.statusCode, headers: headers(of: http)) {
                return .unavailable(failure)
            }

            guard let payload = try? JSONDecoder().decode(AppStoreLookupPayload.self, from: data) else {
                return .unavailable(.malformed)
            }
            // Empty results: listing removed or not visible yet. Not an error.
            guard let app = payload.results.first else { return .notNewer }

            var trackURL: URL?
            if let trackViewURL = app.trackViewUrl, !trackViewURL.isEmpty {
                trackURL = URL(string: trackViewURL)
            } else if let trackID = app.trackId {
                trackURL = URL(string: "macappstore://itunes.apple.com/app/id\(trackID)")
            }
            return UpdateDecider.evaluate(appStoreVersion: app.version, trackURL: trackURL, current: current)
        } catch {
            if isCancellation(error) { return nil }
            return .unavailable(UpdateDecider.classify(error: error))
        }
    }

    private nonisolated static func fetchGitHub(session: URLSession, current: String) async -> SourceResult? {
        do {
            let (data, response) = try await session.data(for: gitHubRequest())
            if Task.isCancelled { return nil }

            guard let http = response as? HTTPURLResponse else { return .unavailable(.malformed) }
            // 404: no release published yet (or repository not visible): not an error.
            if http.statusCode == 404 { return .notNewer }
            if let failure = UpdateDecider.classify(status: http.statusCode, headers: headers(of: http)) {
                return .unavailable(failure)
            }

            switch GitHubReleaseDecoder.decode(data) {
            case .success(let release):
                return UpdateDecider.evaluate(gitHub: release, current: current)
            case .failure(let failure):
                return .unavailable(failure)
            }
        } catch {
            if isCancellation(error) { return nil }
            return .unavailable(UpdateDecider.classify(error: error))
        }
    }

    // MARK: - Persistence

    private func shouldPerformAutomaticCheck(intervalDays: Int) -> Bool {
        let minDays = max(intervalDays, 1)
        let interval = TimeInterval(minDays * 24 * 60 * 60)

        guard let lastCheckAt = defaults.object(forKey: Keys.lastAutomaticCheckAt) as? Date else {
            return true
        }

        return now().timeIntervalSince(lastCheckAt) >= interval
    }

    private func clearKnownUpdateIfCurrentVersionCatchesUp() {
        guard let known = knownUpdate else { return }

        if VersionComparator.compare(currentVersionProvider(), known.version) != .orderedAscending {
            clearKnownUpdate()
        }
    }

    private func loadKnownUpdateFromDefaults() {
        guard let raw = defaults.data(forKey: Keys.knownUpdate) else {
            knownUpdate = nil
            return
        }

        knownUpdate = try? JSONDecoder().decode(KnownUpdate.self, from: raw)
    }

    private func saveKnownUpdateToDefaults(_ update: KnownUpdate) {
        guard let encoded = try? JSONEncoder().encode(update) else { return }
        defaults.set(encoded, forKey: Keys.knownUpdate)
    }

    private func clearKnownUpdate() {
        knownUpdate = nil
        defaults.removeObject(forKey: Keys.knownUpdate)
    }
}

private nonisolated struct AppStoreLookupPayload: Decodable {
    let results: [AppStoreResult]
}

private nonisolated struct AppStoreResult: Decodable {
    let version: String
    let trackViewUrl: String?
    let trackId: Int?
}
