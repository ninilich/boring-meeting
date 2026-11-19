import Foundation

/// Pure helpers for the meeting list search.
enum MeetingListFilter {
    /// Trims whitespace and newlines; an empty result means "no filter" (nil).
    static func normalizedQuery(_ q: String) -> String? {
        let trimmed = q.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Case- and diacritic-insensitive match on the title, then on the transcript.
    static func matches(title: String, transcript: String, query: String) -> Bool {
        title.localizedStandardContains(query) || transcript.localizedStandardContains(query)
    }

    /// Returns the meetings matching `query`, preserving input order.
    /// A nil or whitespace-only query returns the input unchanged.
    static func apply(_ meetings: [Meeting], query: String?) -> [Meeting] {
        guard let query, let normalized = normalizedQuery(query) else { return meetings }
        return meetings.filter {
            matches(title: $0.title, transcript: $0.transcript, query: normalized)
        }
    }

    /// Selection restricted to the visible meetings.
    static func prunedSelection(selection: Set<UUID>, visibleIDs: Set<UUID>) -> Set<UUID> {
        selection.intersection(visibleIDs)
    }
}

struct MeetingDayGroup: Equatable {
    let day: Date
    let ids: [UUID]
}

/// Pure helpers for grouping the meeting list by calendar day.
enum MeetingDayGrouping {
    /// `now` is unused and kept only to match the specified signature.
    /// Newest day first; items keep their input order inside a day.
    static func group(_ items: [(id: UUID, date: Date)], calendar: Calendar, now: Date) -> [MeetingDayGroup] {
        var idsByDay: [Date: [UUID]] = [:]
        for item in items {
            idsByDay[calendar.startOfDay(for: item.date), default: []].append(item.id)
        }
        return idsByDay
            .map { MeetingDayGroup(day: $0.key, ids: $0.value) }
            .sorted { $0.day > $1.day }
    }

    /// "Today", "Yesterday", otherwise a medium-style date.
    static func headerTitle(for day: Date, calendar: Calendar, now: Date) -> String {
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        return day.formatted(
            Date.FormatStyle(date: .abbreviated, time: .omitted,
                             locale: calendar.locale ?? .current,
                             calendar: calendar, timeZone: calendar.timeZone)
        )
    }
}
