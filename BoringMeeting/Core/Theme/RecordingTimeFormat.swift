import Foundation

nonisolated enum RecordingTimeFormat {
    private static let maxSeconds: TimeInterval = 359_999

    /// MM:SS below one hour, H:MM:SS from one hour. Fractions truncate. NaN, infinite and negative -> "00:00".
    /// Values above 359_999 s show "99:59:59".
    static func mainTimer(_ elapsed: TimeInterval) -> String {
        guard elapsed.isFinite, elapsed >= 0 else { return "00:00" }
        let total = Int(min(elapsed, maxSeconds))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        if h == 0 { return String(format: "%02d:%02d", m, s) }
        return String(format: "%d:%02d:%02d", h, m, s)
    }
}
