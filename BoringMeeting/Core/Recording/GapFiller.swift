import Foundation

/// Pure timestamp math that keeps a track aligned with real time: silence is inserted for a gap
/// between buffers (a re-attach or restart), and buffers that overlap earlier audio are dropped.
nonisolated enum GapFiller {
    /// Gaps up to this size are jitter and are ignored.
    static let threshold: TimeInterval = 0.25
    /// A larger jump is a clock anomaly: write without filling (and re-anchor the timeline).
    /// Kept small so a bogus gap cannot make the writer produce gigabytes of silence.
    static let maxGap: TimeInterval = 10 * 60
    /// Default tolerance for `isUsable`.
    static let clockTolerance: TimeInterval = 5

    enum Decision: Equatable {
        case write
        case insertSilence(frames: Int64)
        case dropDuplicate
    }

    /// `firstTime` and `bufferTime` are host-clock seconds; `framesWritten` is in file frames at `sampleRate`.
    static func decide(
        firstTime: TimeInterval,
        framesWritten: Int64,
        sampleRate: Double,
        bufferTime: TimeInterval
    ) -> Decision {
        guard firstTime.isFinite, bufferTime.isFinite, firstTime >= 0, bufferTime >= 0,
              sampleRate.isFinite, sampleRate > 0, framesWritten >= 0 else {
            return .write
        }
        let expected = firstTime + Double(framesWritten) / sampleRate
        let gap = bufferTime - expected
        guard gap.isFinite else { return .write }

        if gap > threshold, gap <= maxGap {
            let frames = Int64(gap * sampleRate)
            return frames > 0 ? .insertSilence(frames: frames) : .write
        }
        if gap < -threshold {
            return .dropDuplicate
        }
        return .write
    }

    /// Sanity check that a stream's presentation timestamp is on the same clock as the host time:
    /// both are seconds and must be finite, non-negative and within `tolerance` of each other.
    static func isUsable(presentation: TimeInterval, host: TimeInterval,
                         tolerance: TimeInterval = GapFiller.clockTolerance) -> Bool {
        guard presentation.isFinite, host.isFinite, presentation >= 0, host >= 0 else { return false }
        return abs(presentation - host) <= tolerance
    }

    /// Splits `total` frames into pieces of at most `maxChunk` frames (the last one may be shorter).
    static func chunks(_ total: Int64, maxChunk: Int64) -> [Int64] {
        guard total > 0, maxChunk > 0 else { return [] }
        var result: [Int64] = []
        var remaining = total
        while remaining > 0 {
            let piece = min(remaining, maxChunk)
            result.append(piece)
            remaining -= piece
        }
        return result
    }
}
