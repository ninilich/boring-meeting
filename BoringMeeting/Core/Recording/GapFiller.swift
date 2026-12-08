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
        bufferTime: TimeInterval,
        maxGap: TimeInterval = GapFiller.maxGap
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

/// Pure math for aligning a source that attaches after the session started (spec 3.5).
nonisolated enum SessionTimeline {
    /// A late source may be filled with silence up to this long (instead of `GapFiller.maxGap`).
    static let maxLateFill: TimeInterval = 24 * 3600

    /// Frames of silence before the first buffer of a late source. Uses `firstBuffer` (host seconds) when it is
    /// finite and not before `sessionStart`, otherwise `attachedAt`. Returns 0 when the lead is within the jitter
    /// threshold, beyond `cap`, or when any input is invalid.
    static func leadFrames(
        sessionStart: TimeInterval,
        firstBuffer: TimeInterval?,
        attachedAt: TimeInterval,
        sampleRate: Double,
        cap: TimeInterval = SessionTimeline.maxLateFill
    ) -> Int64 {
        guard sessionStart.isFinite, sessionStart >= 0, sampleRate.isFinite, sampleRate > 0, cap.isFinite else { return 0 }
        let target: TimeInterval
        if let firstBuffer, firstBuffer.isFinite, firstBuffer >= sessionStart {
            target = firstBuffer
        } else {
            guard attachedAt.isFinite, attachedAt >= 0 else { return 0 }
            target = attachedAt
        }
        let lead = target - sessionStart
        guard lead.isFinite, lead > GapFiller.threshold, lead <= cap else { return 0 }
        let frames = lead * sampleRate
        guard frames.isFinite, frames < Double(Int64.max) else { return 0 }
        return Int64(frames)
    }
}
