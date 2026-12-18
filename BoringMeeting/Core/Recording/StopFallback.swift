import Foundation

nonisolated enum StopFallbackDecision: Equatable {
    /// mixed.caf, or mic.caf when there is no system audio
    case useNormalFile, useMicOnly, useSystemOnly, fail
}

nonisolated enum StopFallback {
    static let minUsableBytes: Int64 = RecordingFolderPolicy.headerOnlyBytes

    /// Decision when system.caf exists. mixSucceeded: mix finished without throwing.
    /// systemBytes: size of system.caf; used only to fall back to system audio when the mic track is unusable.
    static func decide(mixSucceeded: Bool, micBytes: Int64, systemBytes: Int64 = 0) -> StopFallbackDecision {
        if mixSucceeded { return .useNormalFile }
        if micBytes >= minUsableBytes { return .useMicOnly }
        return systemBytes >= minUsableBytes ? .useSystemOnly : .fail
    }
}

nonisolated enum RecordingStopResult: Equatable {
    /// mixed.caf, or mic.caf when there was no system audio (normal)
    case saved(URL)
    /// mic.caf returned because the mix failed
    case savedMicOnlyAfterMixFailure(URL)
    /// system.caf returned because the mix failed and the mic track was unusable
    case savedSystemOnlyAfterMixFailure(URL)
    /// nothing usable
    case failed
}

/// Anything that can be finalized. Lets the stop path finalize every writer even if one fails.
protocol WriterFinalizing {
    func finalize() throws
}

extension AudioFileWriter: WriterFinalizing {}

enum WriterFinalizer {
    /// Finalizes every writer (a failure of one never skips the others; failures are logged).
    static func finalizeAll(_ writers: [WriterFinalizing?]) {
        for case let writer? in writers {
            do { try writer.finalize() } catch {
                print("❌ Finalize failed: \(error.localizedDescription)")
            }
        }
    }
}
