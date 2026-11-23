import Foundation

nonisolated enum VersionComparator {
    /// Semver-like comparison. Leading `v`/`V` is ignored, missing core components count as 0,
    /// build metadata (`+...`) is ignored and a pre-release (`-...`) ranks below the same core.
    static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let left = parse(lhs)
        let right = parse(rhs)

        let maxCount = max(left.core.count, right.core.count)
        for index in 0..<maxCount {
            let l = index < left.core.count ? left.core[index] : "0"
            let r = index < right.core.count ? right.core[index] : "0"
            let result = compareNumeric(l, r)
            if result != .orderedSame { return result }
        }

        switch (left.preRelease.isEmpty, right.preRelease.isEmpty) {
        case (true, true): return .orderedSame
        case (true, false): return .orderedDescending
        case (false, true): return .orderedAscending
        case (false, false): return comparePreRelease(left.preRelease, right.preRelease)
        }
    }

    /// True for tags like `1.2.0`, `v1.2`, `1.2.0-rc.1`. Rejects junk such as `nightly` or `v`.
    static func isValidReleaseVersion(_ version: String) -> Bool {
        // Validated untrimmed: surrounding whitespace/newlines are not accepted.
        var stripped = version
        if let first = stripped.first, first == "v" || first == "V" {
            stripped.removeFirst()
        }
        return stripped.range(
            of: "^[0-9]+(\\.[0-9]+){0,3}(-[0-9A-Za-z.-]+)?\\z",
            options: .regularExpression
        ) != nil
    }

    // MARK: - Parsing

    private struct Parsed {
        /// Numeric strings (digits only, may have leading zeros).
        var core: [String]
        var preRelease: [String]
    }

    private static func stripPrefix(_ version: String) -> String {
        var value = version.trimmingCharacters(in: .whitespacesAndNewlines)
        if let first = value.first, first == "v" || first == "V" {
            value.removeFirst()
        }
        return value
    }

    private static func parse(_ version: String) -> Parsed {
        var value = stripPrefix(version)

        if let plus = value.firstIndex(of: "+") {
            value = String(value[..<plus])
        }

        var corePart = value
        var prePart = ""
        if let dash = value.firstIndex(of: "-") {
            corePart = String(value[..<dash])
            prePart = String(value[value.index(after: dash)...])
        }

        let core = corePart
            .split(separator: ".", omittingEmptySubsequences: false)
            .map { isAllDigits($0) ? String($0) : "0" }
        let preRelease = prePart.isEmpty
            ? []
            : prePart.split(separator: ".", omittingEmptySubsequences: false).map(String.init)

        return Parsed(core: core, preRelease: preRelease)
    }

    private static func isAllDigits<S: StringProtocol>(_ value: S) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    // MARK: - Comparison helpers

    /// Compares digit-only strings without overflowing on huge values.
    private static func compareNumeric(_ lhs: String, _ rhs: String) -> ComparisonResult {
        let l = trimLeadingZeros(lhs)
        let r = trimLeadingZeros(rhs)
        if l.count != r.count {
            return l.count < r.count ? .orderedAscending : .orderedDescending
        }
        if l == r { return .orderedSame }
        return l < r ? .orderedAscending : .orderedDescending
    }

    private static func trimLeadingZeros(_ value: String) -> String {
        let trimmed = value.drop(while: { $0 == "0" })
        return trimmed.isEmpty ? "0" : String(trimmed)
    }

    private static func comparePreRelease(_ lhs: [String], _ rhs: [String]) -> ComparisonResult {
        for index in 0..<min(lhs.count, rhs.count) {
            let l = lhs[index]
            let r = rhs[index]
            let lNumeric = isAllDigits(l)
            let rNumeric = isAllDigits(r)
            let result: ComparisonResult
            switch (lNumeric, rNumeric) {
            case (true, true): result = compareNumeric(l, r)
            case (true, false): result = .orderedAscending
            case (false, true): result = .orderedDescending
            case (false, false):
                result = l == r ? .orderedSame : (l < r ? .orderedAscending : .orderedDescending)
            }
            if result != .orderedSame { return result }
        }
        if lhs.count == rhs.count { return .orderedSame }
        return lhs.count < rhs.count ? .orderedAscending : .orderedDescending
    }
}
