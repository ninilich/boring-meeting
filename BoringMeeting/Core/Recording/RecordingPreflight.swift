import Foundation

nonisolated enum DiskSpaceLevel: Equatable { case ok, low, unknown }

nonisolated enum DiskSpace {
    static let warnThresholdBytes: Int64 = 1_000_000_000

    static func level(freeBytes: Int64?, warnBelow: Int64 = warnThresholdBytes) -> DiskSpaceLevel {
        guard let freeBytes else { return .unknown }
        return freeBytes < warnBelow ? .low : .ok
    }

    static func lowSpaceMessage(freeBytes: Int64) -> String {
        let free = ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
        return "Only \(free) is free on the disk used for recordings. A long recording may stop when the disk is full. Free up some space, or record anyway."
    }
}

nonisolated enum PreflightConfirmation: Equatable {
    case lowDisk(freeBytes: Int64)
    case transcriptionRunning
}

nonisolated enum RecordingPreflight {
    static func confirmations(freeBytes: Int64?, transcriptionActive: Bool, warnEnabled: Bool) -> [PreflightConfirmation] {
        var result: [PreflightConfirmation] = []
        if transcriptionActive && warnEnabled {
            result.append(.transcriptionRunning)
        }
        if DiskSpace.level(freeBytes: freeBytes) == .low, let freeBytes {
            result.append(.lowDisk(freeBytes: freeBytes))
        }
        return result
    }
}
