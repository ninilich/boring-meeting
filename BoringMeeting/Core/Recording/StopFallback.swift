import Foundation

nonisolated enum StopFallbackDecision: Equatable {
    /// mixed.caf, or mic.caf when there is no system audio
    case useNormalFile, useMicOnly, useSystemOnly, fail
}

nonisolated enum StopFallback {
    static let minUsableBytes: Int64 = RecordingFolderPolicy.headerOnlyBytes

    /// systemExists: system.caf existed when stopping. mixSucceeded: mix finished without throwing.
    /// systemBytes: size of system.caf (0 when absent); used only to fall back to system audio when the mic track is unusable.
    static func decide(systemExists: Bool, mixSucceeded: Bool, micBytes: Int64, systemBytes: Int64 = 0) -> StopFallbackDecision {
        if !systemExists {
            return micBytes >= minUsableBytes ? .useNormalFile : .fail
        }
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
    /// Finalizes every writer (a failure of one never skips the others). Returns one entry per writer, nil = success.
    @discardableResult
    static func finalizeAll(_ writers: [WriterFinalizing?]) -> [Error?] {
        writers.map { writer in
            guard let writer else { return nil }
            do { try writer.finalize(); return nil } catch {
                print("❌ Finalize failed: \(error.localizedDescription)")
                return error
            }
        }
    }
}
