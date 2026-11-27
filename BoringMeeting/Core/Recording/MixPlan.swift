import Foundation

/// Length rules of the offline mix: the mix is as long as the longer track (M1), the shorter one is padded with silence.
nonisolated enum MixPlan {
    /// Frames of the mix at `targetRate`. A track with no frames or an invalid rate counts as empty.
    static func outputFrames(micFrames: Int64, micRate: Double, systemFrames: Int64, systemRate: Double,
                             targetRate: Double) -> Int64 {
        max(scaled(micFrames, from: micRate, to: targetRate), scaled(systemFrames, from: systemRate, to: targetRate))
    }

    private static func scaled(_ frames: Int64, from rate: Double, to targetRate: Double) -> Int64 {
        guard frames > 0, rate.isFinite, rate > 0, targetRate.isFinite, targetRate > 0 else { return 0 }
        let value = (Double(frames) * targetRate / rate).rounded()
        return value >= Double(Int64.max) ? Int64.max : Int64(value)
    }
}
