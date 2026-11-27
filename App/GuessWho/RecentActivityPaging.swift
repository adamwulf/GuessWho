import Foundation

/// Paging and subtitle text for the contact card's "Recent Events" and
/// "Recent Email" sections. Each section first shows its `pageSize` newest
/// rows, and each tap of its "Show More" footer shows `pageSize` more.
///
/// The shown count is the card's per-view `@State`, so it survives a reload
/// of the same card. A reload can leave fewer rows than the shown count, so
/// every read clamps to the rows that exist.
enum RecentActivityPaging {
    static let pageSize = 10

    /// How many rows the section shows.
    static func visibleCount(shown: Int, total: Int) -> Int {
        min(shown, total)
    }

    /// Whether some rows are still hidden behind "Show More".
    static func hasMore(shown: Int, total: Int) -> Bool {
        total > shown
    }

    /// The shown count after one "Show More" tap.
    static func shownCount(afterShowingMore shown: Int) -> Int {
        shown + pageSize
    }

    /// "Showing 10 of 57" while rows are hidden, else "57 events" or
    /// "1 event".
    static func countText(shown: Int, total: Int, singular: String, plural: String) -> String {
        if hasMore(shown: shown, total: total) {
            return "Showing \(visibleCount(shown: shown, total: total)) of \(total)"
        }
        return total == 1 ? "1 \(singular)" : "\(total) \(plural)"
    }

    /// The Recent Events subtitle, such as
    /// "Showing 10 of 57 · Searched Nov 2016 – Nov 2027". `searched` is the
    /// window the events came from, shown as a localized month-and-year
    /// range; without one the subtitle is the count alone.
    static func eventsSubtitle(
        shown: Int,
        total: Int,
        searched window: DateInterval?,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let count = countText(shown: shown, total: total, singular: "event", plural: "events")
        guard let window else { return count }
        let range = Date.IntervalFormatStyle(
            locale: locale,
            calendar: locale.calendar,
            timeZone: timeZone
        )
        .month(.abbreviated)
        .year()
        .format(window.start..<window.end)
        return "\(count) · Searched \(range)"
    }

    /// The Recent Email subtitle, such as "Showing 10 of 43 · Since Mar 4, 2026".
    /// `oldest` is the oldest message the section can show, as a localized
    /// abbreviated date; without one the subtitle is the count alone.
    static func emailSubtitle(
        shown: Int,
        total: Int,
        oldest: Date?,
        locale: Locale = .autoupdatingCurrent,
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let count = countText(shown: shown, total: total, singular: "email", plural: "emails")
        guard let oldest else { return count }
        let date = Date.FormatStyle(
            date: .abbreviated,
            time: .omitted,
            locale: locale,
            calendar: locale.calendar,
            timeZone: timeZone
        )
        .format(oldest)
        return "\(count) · Since \(date)"
    }
}
