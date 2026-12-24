import CalendarModule
import Foundation
import Testing

struct CalendarModuleTests {
    @Test func selectsNextNonAllDayEventWithinLeadWindow() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let allDay = CalendarEventSnapshot(
            id: "all-day",
            title: "Holiday",
            startDate: now.addingTimeInterval(60),
            endDate: now.addingTimeInterval(3600),
            isAllDay: true
        )
        let farFuture = CalendarEventSnapshot(
            id: "far",
            title: "Later Sync",
            startDate: now.addingTimeInterval(25 * 60),
            endDate: now.addingTimeInterval(55 * 60)
        )
        let soon = CalendarEventSnapshot(
            id: "soon",
            title: "Design Review",
            startDate: now.addingTimeInterval(5 * 60),
            endDate: now.addingTimeInterval(35 * 60)
        )

        let picked = CalendarCountdownLogic.activeCountdownEvent(
            from: [allDay, farFuture, soon],
            now: now,
            leadTimeMinutes: 10
        )
        #expect(picked?.id == "soon")
    }

    @Test func formatsCountdownMinutesAndSeconds() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(CalendarCountdownLogic.formatCountdown(to: now.addingTimeInterval(5), now: now) == "0:05")
        #expect(CalendarCountdownLogic.formatCountdown(to: now.addingTimeInterval(125), now: now) == "2:05")
        #expect(CalendarCountdownLogic.formatCountdown(to: now.addingTimeInterval(-10), now: now) == "Now")
    }

    @Test func extractsMeetingURLFromNotesOrLocation() {
        let url = CalendarCountdownLogic.extractMeetingURL(
            url: nil,
            location: "Join at https://meet.google.com/abc-defg-hij",
            notes: nil
        )
        #expect(url?.absoluteString == "https://meet.google.com/abc-defg-hij")
    }
}
