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
}
