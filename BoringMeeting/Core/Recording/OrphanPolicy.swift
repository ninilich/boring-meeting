import Foundation

nonisolated enum OrphanAction: Equatable {
    case deleteOutright, moveToTrash
}

/// Decides which unreferenced recording folders the launch sweep may remove, and how.
nonisolated enum OrphanPolicy {
    static let minAge: TimeInterval = 300
    static let minAudioSeconds: Double = 3
    static let maxActionsPerLaunch = 20

    /// Empty array when more than `maxActionsPerLaunch` folders qualify (points to a database problem).
    static func plan(
        folders: [RecordingFolderInfo],
        knownFolderNames: Set<String>,
        now: Date
    ) -> [(folder: RecordingFolderInfo, action: OrphanAction)] {
        let candidates = folders.filter { folder in
            folder.name.hasPrefix("recording_")
                && !knownFolderNames.contains(folder.name)
                && now.timeIntervalSince(folder.newestModification) >= minAge
        }
        guard candidates.count <= maxActionsPerLaunch else { return [] }
        return candidates.map { (folder: $0, action: action(for: $0)) }
    }

    /// True when the store has no meetings but recording folders exist: the store may be empty because of a
    /// failed migration or a moved store, so nothing is swept. (Deleting every meeting removes its folder.)
    static func shouldSkipSweep(meetingCount: Int, folderCount: Int) -> Bool {
        meetingCount == 0 && folderCount > 0
    }

    /// Every path component of `path` with the `recording_` prefix (relative, absolute, "./" and nested forms).
    static func knownFolderNames(fromAudioPath path: String) -> [String] {
        path.split(separator: "/").map(String.init).filter { $0.hasPrefix("recording_") }
    }

    static func action(for folder: RecordingFolderInfo) -> OrphanAction {
        if folder.hasUnaccountedData { return .moveToTrash }
        if folder.files.isEmpty { return .deleteOutright }
        let entries = folder.files.map { (name: $0.name, bytes: $0.bytes) }
        if RecordingFolderPolicy.isDiscardable(entries: entries) { return .deleteOutright }
        if let seconds = folder.audioSeconds, seconds < minAudioSeconds { return .deleteOutright }
        return .moveToTrash
    }
}
