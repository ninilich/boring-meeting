import Foundation

// Pure decision layer for the dual-source update check (App Store + open source releases).
// No networking and no clock access in this file.

nonisolated enum UpdateSource: String, Codable, Equatable {
    case appStore
    case gitHub
}

nonisolated enum UpdateFailure: Error, Equatable {
    case offline
    case rateLimited
    case http(Int)
    case malformed
    case other(String)
}

nonisolated enum SourceResult: Equatable {
    case newer(version: String, url: URL?)
    case notNewer
    case unavailable(UpdateFailure)
}

nonisolated enum UpdateDecision: Equatable {
    case appStoreUpdate(version: String, url: URL?)
    case gitHubUpdate(version: String, url: URL)
    case upToDate(unreachable: UpdateSource?)
    case failed(UpdateFailure)
}

nonisolated struct GitHubRelease: Equatable {
    let version: String
    let pageURL: URL
    let isDraft: Bool
    let isPrerelease: Bool
}

// MARK: - Constants

nonisolated enum UpdateEndpoints {
    static let releasesPageURL = URL(string: "https://github.com/ninilich/boring-meeting/releases")!
    static let latestReleasePageURL = URL(string: "https://github.com/ninilich/boring-meeting/releases/latest")!
    static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/ninilich/boring-meeting/releases/latest")!
    static let userAgent = "BoringMeeting-UpdateCheck"
}

// MARK: - Decider

nonisolated enum UpdateDecider {
    /// An empty or whitespace-only version is `.unavailable(.malformed)`.
    /// An empty iTunes `results` array (delisted app) is mapped to `.notNewer` by the service
    /// without calling this function.
    static func evaluate(appStoreVersion: String, trackURL: URL?, current: String) -> SourceResult {
        let version = appStoreVersion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !version.isEmpty else {
            return .unavailable(.malformed)
        }
        guard VersionComparator.compare(version, current) == .orderedDescending else {
            return .notNewer
        }
        return .newer(version: version, url: trackURL)
    }

    static func evaluate(gitHub release: GitHubRelease, current: String) -> SourceResult {
        if release.isDraft || release.isPrerelease { return .notNewer }
        guard VersionComparator.compare(release.version, current) == .orderedDescending else {
            return .notNewer
        }
        return .newer(version: release.version, url: release.pageURL)
    }

    static func decide(appStore: SourceResult, gitHub: SourceResult) -> UpdateDecision {
        switch (appStore, gitHub) {
        case let (.newer(version, url), _):
            return .appStoreUpdate(version: version, url: url)
        case let (_, .newer(version, url)):
            return .gitHubUpdate(version: version, url: url ?? UpdateEndpoints.releasesPageURL)
        case (.notNewer, .notNewer):
            return .upToDate(unreachable: nil)
        case (.unavailable, .notNewer):
            return .upToDate(unreachable: .appStore)
        case (.notNewer, .unavailable):
            return .upToDate(unreachable: .gitHub)
        case let (.unavailable(a), .unavailable(g)):
            if a == .offline || g == .offline { return .failed(.offline) }
            if g == .rateLimited { return .failed(.rateLimited) }
            return .failed(a)
        }
    }

    static func shouldStampCheckDate(_ decision: UpdateDecision) -> Bool {
        switch decision {
        case .appStoreUpdate, .gitHubUpdate: return true
        case .upToDate(let unreachable): return unreachable == nil
        case .failed: return false
        }
    }

    static func classify(error: Error) -> UpdateFailure {
        if let urlError = error as? URLError {
            switch urlError.code {
            case .notConnectedToInternet, .networkConnectionLost, .timedOut,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .offline
            default:
                return .other(urlError.localizedDescription)
            }
        }
        return .other(error.localizedDescription)
    }

    /// nil for 2xx. A GitHub 404 is handled by the caller as `.notNewer`.
    static func classify(status: Int, headers: [String: String]) -> UpdateFailure? {
        if (200..<300).contains(status) { return nil }
        if status == 429 { return .rateLimited }
        if status == 403 {
            let remaining = headers.first { $0.key.lowercased() == "x-ratelimit-remaining" }?.value
            if remaining?.trimmingCharacters(in: .whitespaces) == "0" { return .rateLimited }
        }
        return .http(status)
    }
}

// MARK: - GitHub decoder

nonisolated enum GitHubReleaseDecoder {
    private struct Payload: Decodable {
        let tag_name: String?
        let html_url: String?
        let draft: Bool?
        let prerelease: Bool?
    }

    static func decode(_ data: Data) -> Result<GitHubRelease, UpdateFailure> {
        guard let payload = try? JSONDecoder().decode(Payload.self, from: data),
              let tag = payload.tag_name else {
            return .failure(.malformed)
        }
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard VersionComparator.isValidReleaseVersion(trimmed) else {
            return .failure(.malformed)
        }
        var version = trimmed
        if let first = version.first, first == "v" || first == "V" {
            version.removeFirst()
        }
        return .success(GitHubRelease(
            version: version,
            pageURL: validatedPageURL(payload.html_url),
            isDraft: payload.draft ?? false,
            isPrerelease: payload.prerelease ?? false
        ))
    }

    static func validatedPageURL(_ raw: String?) -> URL {
        guard let raw, let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              url.host?.lowercased() == "github.com",
              url.port == nil,
              url.user == nil,
              isReleasesPath(url.path) else {
            return UpdateEndpoints.latestReleasePageURL
        }
        return url
    }

    private static func isReleasesPath(_ path: String) -> Bool {
        let base = "/ninilich/boring-meeting/releases"
        guard path == base || path.hasPrefix(base + "/") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }
}

// MARK: - Messages

nonisolated enum UpdateMessages {
    static let checking = "Checking for updates..."
    static let upToDate = "You're up to date."
    static let upToDateAppStoreUnreachable = "You're up to date on open source releases. Couldn't reach the App Store."
    static let upToDateOpenSourceUnreachable = "You're up to date on the App Store. Couldn't check open source releases."
    static let offline = "No internet connection. Try again later."
    static let temporarilyUnavailable = "Couldn't check for updates right now. Try again later."
    static let genericFailure = "Couldn't check for updates. Try again later."

    static let openInAppStoreButton = "Open in App Store"
    static let openReleasePageButton = "Open release page"
    static let openSourceUpdateNote = "If you installed from the App Store, it may appear there later, or not at all."

    static let openSourceReleasesLink = "Open source releases"
    static let openSourceDataNote = "Data and settings are not migrated between App Store and open source builds. To switch, reinstall and keep your own copy of your recordings."

    static func generalCaption(intervalDays: Int) -> String {
        "Checks the App Store and open source releases for a newer version every \(intervalDays) days."
    }

    static func appStoreUpdate(version: String) -> String {
        "A new version (\(version)) is available."
    }

    static func openSourceUpdate(version: String) -> String {
        "A new open source release (\(version)) is available."
    }

    static func text(for decision: UpdateDecision) -> String {
        switch decision {
        case let .appStoreUpdate(version, _):
            return appStoreUpdate(version: version)
        case let .gitHubUpdate(version, _):
            return openSourceUpdate(version: version)
        case .upToDate(let unreachable):
            switch unreachable {
            case nil: return upToDate
            case .appStore?: return upToDateAppStoreUnreachable
            case .gitHub?: return upToDateOpenSourceUnreachable
            }
        case .failed(let failure):
            switch failure {
            case .offline: return offline
            case .rateLimited: return temporarilyUnavailable
            case .http, .malformed, .other: return genericFailure
            }
        }
    }

    /// Every user-visible string of this feature (used to guard the wording).
    /// Every new UI string added to this enum must also be added here.
    static var allStrings: [String] {
        [
            checking, upToDate, upToDateAppStoreUnreachable, upToDateOpenSourceUnreachable,
            offline, temporarilyUnavailable, genericFailure,
            openInAppStoreButton, openReleasePageButton, openSourceUpdateNote,
            openSourceReleasesLink, openSourceDataNote, generalCaption(intervalDays: 3),
            appStoreUpdate(version: "1.0.0"), openSourceUpdate(version: "1.0.0")
        ]
    }
}
