import Foundation

/// Shared title normalization for the UI rename path and the CLI API.
nonisolated enum MeetingTitle {
    static let maxLength = 200

    private static let lineBreakScalars: Set<Unicode.Scalar> = [
        "\n", "\r", "\t", "\u{2028}", "\u{2029}"
    ]

    /// Returns the cleaned title, or nil when it is empty after normalization.
    static func normalized(_ raw: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for scalar in raw.unicodeScalars {
            scalars.append(lineBreakScalars.contains(scalar) ? " " : scalar)
        }
        var title = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        if title.count > maxLength {
            title = String(title.prefix(maxLength)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return title.isEmpty ? nil : title
    }
}
