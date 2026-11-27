import Foundation
import Testing
@testable import GuessWho

/// The contact card's Recent Events / Recent Email paging: a page of ten,
/// ten more per "Show More" tap, and the subtitle that counts them.
@Suite("Recent activity paging")
struct RecentActivityPagingTests {
    private let locale = Locale(identifier: "en_US")
    private let utc = TimeZone(identifier: "UTC")!

    private func utcDate(_ year: Int, _ month: Int, _ day: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    @Test
    func firstPageIsTenRows() {
        #expect(RecentActivityPaging.pageSize == 10)
        #expect(RecentActivityPaging.visibleCount(shown: RecentActivityPaging.pageSize, total: 57) == 10)
        #expect(RecentActivityPaging.hasMore(shown: RecentActivityPaging.pageSize, total: 57))
    }

    @Test
    func showMoreAddsOnePage() {
        #expect(RecentActivityPaging.shownCount(afterShowingMore: 10) == 20)
        #expect(RecentActivityPaging.shownCount(afterShowingMore: 20) == 30)
    }

    @Test
    func showMoreHidesOnceEveryRowShows() {
        #expect(!RecentActivityPaging.hasMore(shown: 10, total: 10))
        #expect(!RecentActivityPaging.hasMore(shown: 10, total: 3))
        #expect(!RecentActivityPaging.hasMore(shown: 60, total: 57))
        #expect(RecentActivityPaging.hasMore(shown: 50, total: 57))
    }

    @Test
    func aShrunkTotalShowsWhatExists() {
        // A reload can leave fewer rows than the user already revealed.
        #expect(RecentActivityPaging.visibleCount(shown: 30, total: 15) == 15)
        #expect(RecentActivityPaging.visibleCount(shown: 10, total: 0) == 0)
    }

    @Test
    func countTextWhileRowsAreHidden() {
        #expect(RecentActivityPaging.countText(shown: 10, total: 57, singular: "event", plural: "events")
            == "Showing 10 of 57")
        #expect(RecentActivityPaging.countText(shown: 50, total: 57, singular: "event", plural: "events")
            == "Showing 50 of 57")
    }

    @Test
    func countTextOnceEveryRowShows() {
        #expect(RecentActivityPaging.countText(shown: 60, total: 57, singular: "event", plural: "events")
            == "57 events")
        #expect(RecentActivityPaging.countText(shown: 10, total: 10, singular: "event", plural: "events")
            == "10 events")
        #expect(RecentActivityPaging.countText(shown: 10, total: 1, singular: "event", plural: "events")
            == "1 event")
    }

    @Test
    func eventsSubtitleNamesTheSearchedMonths() {
        let window = DateInterval(start: utcDate(2016, 11, 27), end: utcDate(2027, 11, 27))

        let partial = RecentActivityPaging.eventsSubtitle(
            shown: 10, total: 57, searched: window, locale: locale, timeZone: utc
        )
        let all = RecentActivityPaging.eventsSubtitle(
            shown: 60, total: 57, searched: window, locale: locale, timeZone: utc
        )
        let one = RecentActivityPaging.eventsSubtitle(
            shown: 10, total: 1, searched: window, locale: locale, timeZone: utc
        )

        // The range comes from the system's interval format, whose spacing
        // around the dash varies by OS version, so check its parts.
        #expect(partial.hasPrefix("Showing 10 of 57 · Searched "))
        #expect(all.hasPrefix("57 events · Searched "))
        #expect(one.hasPrefix("1 event · Searched "))
        for subtitle in [partial, all, one] {
            #expect(subtitle.contains("Nov 2016"))
            #expect(subtitle.contains("Nov 2027"))
        }
    }

    @Test
    func eventsSubtitleWithoutAWindowIsTheCount() {
        #expect(RecentActivityPaging.eventsSubtitle(shown: 10, total: 57, searched: nil) == "Showing 10 of 57")
        #expect(RecentActivityPaging.eventsSubtitle(shown: 10, total: 4, searched: nil) == "4 events")
    }

    @Test
    func emailSubtitleNamesTheOldestDate() {
        let oldest = utcDate(2026, 3, 4)

        #expect(RecentActivityPaging.emailSubtitle(
            shown: 10, total: 43, oldest: oldest, locale: locale, timeZone: utc
        ) == "Showing 10 of 43 · Since Mar 4, 2026")
        #expect(RecentActivityPaging.emailSubtitle(
            shown: 50, total: 43, oldest: oldest, locale: locale, timeZone: utc
        ) == "43 emails · Since Mar 4, 2026")
        #expect(RecentActivityPaging.emailSubtitle(
            shown: 10, total: 1, oldest: oldest, locale: locale, timeZone: utc
        ) == "1 email · Since Mar 4, 2026")
    }

    @Test
    func emailSubtitleWithoutADateIsTheCount() {
        #expect(RecentActivityPaging.emailSubtitle(shown: 10, total: 2, oldest: nil) == "2 emails")
    }
}
