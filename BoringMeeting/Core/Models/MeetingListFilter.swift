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
    /// True for the single merged group of everything 7 or more calendar days old.
    var isEarlier: Bool = false
}

/// Pure helpers for grouping the meeting list by calendar day.
enum MeetingDayGrouping {
    /// Calendar days from `date` to `now` before which items go into the "Earlier" group.
    private static let earlierThresholdDays = 7

    /// Newest day first; items keep their input order inside a group.
    /// Items 7 or more calendar days before `now` are merged into one trailing "Earlier" group
    /// whose `day` is the start of day of its newest item. Future dates keep their own day group.
    static func group(_ items: [(id: UUID, date: Date)], calendar: Calendar, now: Date) -> [MeetingDayGroup] {
        let today = calendar.startOfDay(for: now)
        var idsByDay: [Date: [UUID]] = [:]
        var earlierIDs: [UUID] = []
        var earlierNewest: Date?
        for item in items {
            let day = calendar.startOfDay(for: item.date)
            let diff = calendar.dateComponents([.day], from: day, to: today).day ?? 0
            if diff >= earlierThresholdDays {
                earlierIDs.append(item.id)
                if earlierNewest.map({ day > $0 }) ?? true { earlierNewest = day }
            } else {
                idsByDay[day, default: []].append(item.id)
            }
        }
        var groups = idsByDay
            .map { MeetingDayGroup(day: $0.key, ids: $0.value) }
            .sorted { $0.day > $1.day }
        if let earlierNewest {
            groups.append(MeetingDayGroup(day: earlierNewest, ids: earlierIDs, isEarlier: true))
        }
        return groups
    }

    /// "Earlier" for the merged group, otherwise the day header.
    static func title(for group: MeetingDayGroup, calendar: Calendar, now: Date) -> String {
        group.isEarlier ? "Earlier" : headerTitle(for: group.day, calendar: calendar, now: now)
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
