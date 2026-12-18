import Foundation

/// Rules for recording folders that hold no usable audio.
nonisolated enum RecordingFolderPolicy {
    static let headerOnlyBytes: Int64 = 65_536

    /// Every entry must be mic.caf or system.caf and smaller than `headerOnlyBytes`.
    static func isDiscardable(entries: [(name: String, bytes: Int64)]) -> Bool {
        entries.allSatisfy { entry in
            (entry.name == "mic.caf" || entry.name == "system.caf") && entry.bytes < headerOnlyBytes
        }
    }

    /// Stricter rule for cleanup after a failed stop: the total size must also stay below `headerOnlyBytes`.
    nonisolated static func isDiscardableAfterFailedStop(entries: [(name: String, bytes: Int64)]) -> Bool {
        isDiscardable(entries: entries) && entries.reduce(0) { $0 + $1.bytes } < headerOnlyBytes
    }
}
