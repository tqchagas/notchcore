import AppKit
import EventKit
import Foundation
import NotchCoreKit
import SwiftUI

public struct CalendarEventSnapshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let startDate: Date
    public let endDate: Date
    public let isAllDay: Bool
    public let calendarTitle: String
    public let meetingURL: URL?

    public init(
        id: String,
        title: String,
        startDate: Date,
        endDate: Date,
        isAllDay: Bool = false,
        calendarTitle: String = "",
        meetingURL: URL? = nil
    ) {
        self.id = id
        self.title = title
        self.startDate = startDate
        self.endDate = endDate
        self.isAllDay = isAllDay
        self.calendarTitle = calendarTitle
        self.meetingURL = meetingURL
    }
}

public enum CalendarCountdownLogic {
    private static let meetingHosts = [
        "meet.google.com",
        "zoom.us",
        "teams.microsoft.com",
        "teams.live.com",
        "webex.com",
        "facetime.apple.com",
        "around.co",
        "whereby.com"
    ]

    public static func extractMeetingURL(url: URL?, location: String?, notes: String?) -> URL? {
        let candidates = [url?.absoluteString, location, notes].compactMap { $0 }
        for text in candidates {
            if let found = firstURL(in: text, requiringMeetingHost: true) {
                return found
            }
        }
        if let url, let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" {
            return url
        }
        return nil
    }

    private static func firstURL(in text: String, requiringMeetingHost: Bool) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        for match in detector.matches(in: text, options: [], range: range) {
            guard let url = match.url,
                  let host = url.host?.lowercased() else { continue }
            if !requiringMeetingHost || meetingHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
                return url
            }
        }
        return nil
    }

    public static func activeCountdownEvent(
        from events: [CalendarEventSnapshot],
        now: Date,
        leadTimeMinutes: Int
    ) -> CalendarEventSnapshot? {
        let leadSeconds = TimeInterval(max(1, leadTimeMinutes) * 60)
        let graceAfterStart: TimeInterval = 120
        return events
            .filter { event in
                !event.isAllDay
                    && event.endDate > now
                    && event.startDate <= now.addingTimeInterval(leadSeconds)
                    && event.startDate >= now.addingTimeInterval(-graceAfterStart)
            }
            .sorted { $0.startDate < $1.startDate }
            .first
    }

    public static func formatCountdown(to startDate: Date, now: Date) -> String {
        let remaining = startDate.timeIntervalSince(now)
        if remaining <= 0 {
            return "Now"
        }
        let totalSeconds = max(1, Int(ceil(remaining)))
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

@MainActor
@Observable
public final class CalendarModule: LiveActivityProvider, PeekContentProvider, HomeCardProvider, SettingsSectionProvider {
    public let id = "calendar"
    public let displayName = "Calendar"
    public let iconSystemName = "calendar.badge.clock"
    public let requiredPermissions: [PermissionKind] = [.calendar]
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 16
    public let cardSize: HomeCardSize = .compact
    public let settingsOrder = 16

    private static let leadTimeKey = "notchcore.calendar.leadTimeMinutes"

    public var leadTimeMinutes: Int = 10 {
        didSet {
            let clamped = max(1, min(60, leadTimeMinutes))
            if leadTimeMinutes != clamped {
                leadTimeMinutes = clamped
                return
            }
            UserDefaults.standard.set(leadTimeMinutes, forKey: Self.leadTimeKey)
            publishLiveActivity(now: Date())
        }
    }

    public private(set) var isAuthorized: Bool = false
    public private(set) var isDenied: Bool = false
    public private(set) var upcomingEvents: [CalendarEventSnapshot] = []
    public private(set) var activeCountdownEvent: CalendarEventSnapshot?

    private let permissions: PermissionCenter
    @ObservationIgnored private let eventStore = EKEventStore()
    @ObservationIgnored private nonisolated(unsafe) var storeChangedObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var refreshTask: Task<Void, Never>?
    @ObservationIgnored private nonisolated(unsafe) var countdownTickTask: Task<Void, Never>?

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>

    public init(permissions: PermissionCenter) {
        self.permissions = permissions
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let saved = UserDefaults.standard.integer(forKey: Self.leadTimeKey)
        if saved > 0 {
            self.leadTimeMinutes = saved
        }
    }

    deinit {
        if let storeChangedObserver {
            NotificationCenter.default.removeObserver(storeChangedObserver)
        }
        refreshTask?.cancel()
        countdownTickTask?.cancel()
    }

    public func start() async {
        guard state != .running else { return }
        syncAuthorizationStatus()

        storeChangedObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged,
            object: eventStore,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshEvents()
            }
        }

        if isAuthorized {
            state = .running
            refreshEvents()
            startLoops()
        } else {
            state = .needsPermission(.calendar)
        }
    }

    public func stop() async {
        if let storeChangedObserver {
            NotificationCenter.default.removeObserver(storeChangedObserver)
            self.storeChangedObserver = nil
        }
        refreshTask?.cancel()
        refreshTask = nil
        countdownTickTask?.cancel()
        countdownTickTask = nil
        upcomingEvents = []
        activeCountdownEvent = nil
        activitiesContinuation?.yield([])
        state = .stopped
    }

    public func requestAccess() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            let status = EKEventStore.authorizationStatus(for: .event)
            if status == .denied || status == .restricted {
                self.permissions.openSystemSettings(for: .calendar)
                return
            }
            NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
            try? await Task.sleep(for: .milliseconds(180))
            let granted = (try? await self.eventStore.requestFullAccessToEvents()) ?? false
            self.syncAuthorizationStatus()
            if granted || self.isAuthorized {
                self.state = .running
                self.refreshEvents()
                self.startLoops()
            } else {
                self.state = .needsPermission(.calendar)
            }
        }
    }

    public func openSystemSettings() {
        permissions.openSystemSettings(for: .calendar)
    }

    public func joinMeeting(_ event: CalendarEventSnapshot) {
        guard let url = event.meetingURL else { return }
        NSWorkspace.shared.open(url)
    }

    private func syncAuthorizationStatus() {
        let status = EKEventStore.authorizationStatus(for: .event)
        isAuthorized = (status == .fullAccess)
        isDenied = (status == .denied || status == .restricted)
    }

    private func startLoops() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard !Task.isCancelled, let self else { break }
                self.refreshEvents()
            }
        }

        countdownTickTask?.cancel()
        countdownTickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { break }
                if self.activeCountdownEvent != nil {
                    self.publishLiveActivity(now: Date())
                }
            }
        }
    }

    public func refreshEvents(now: Date = Date()) {
        syncAuthorizationStatus()
        guard isAuthorized else {
            upcomingEvents = []
            activeCountdownEvent = nil
            activitiesContinuation?.yield([])
            return
        }

        let start = now.addingTimeInterval(-120)
        let end = Calendar.current.date(byAdding: .hour, value: 24, to: now) ?? now.addingTimeInterval(86_400)
        let predicate = eventStore.predicateForEvents(withStart: start, end: end, calendars: nil)
        let ekEvents = eventStore.events(matching: predicate)

        upcomingEvents = ekEvents
            .filter { $0.endDate > now && $0.status != .canceled }
            .sorted { $0.startDate < $1.startDate }
            .prefix(8)
            .map { event in
                CalendarEventSnapshot(
                    id: event.eventIdentifier ?? UUID().uuidString,
                    title: event.title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                        ? (event.title ?? "Event")
                        : "Untitled Event",
                    startDate: event.startDate,
                    endDate: event.endDate,
                    isAllDay: event.isAllDay,
                    calendarTitle: event.calendar.title,
                    meetingURL: CalendarCountdownLogic.extractMeetingURL(
                        url: event.url,
                        location: event.location,
                        notes: event.notes
                    )
                )
            }

        publishLiveActivity(now: now)
    }

    private func publishLiveActivity(now: Date) {
        guard isAuthorized else {
            activeCountdownEvent = nil
            activitiesContinuation?.yield([])
            return
        }
        guard let next = CalendarCountdownLogic.activeCountdownEvent(
            from: upcomingEvents,
            now: now,
            leadTimeMinutes: leadTimeMinutes
        ) else {
            activeCountdownEvent = nil
            activitiesContinuation?.yield([])
            return
        }

        activeCountdownEvent = next
        let countdown = CalendarCountdownLogic.formatCountdown(to: next.startDate, now: now)
        activitiesContinuation?.yield([
            LiveActivityItem(
                id: "calendar-upcoming",
                moduleID: id,
                title: next.title,
                subtitle: countdown,
                iconSystemName: "calendar.badge.clock",
                accentColorName: "orange",
                priority: .runningShell,
                isAnimated: false,
                compactTitleHidden: true
            )
        ])
    }

    public func makePeekView(for activityID: String) -> AnyView? {
        guard let event = activeCountdownEvent else { return nil }
        return AnyView(CalendarPeekView(module: self, event: event))
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(CalendarHomeCardView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(CalendarSettingsView(module: self))
    }
}

private struct CalendarPeekView: View {
    let module: CalendarModule
    let event: CalendarEventSnapshot

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "calendar.badge.clock")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(NotchTheme.amber)
                .frame(width: 34, height: 34)
                .background(NotchTheme.amber.opacity(0.18), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                Text(event.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text("\(Self.timeFormatter.string(from: event.startDate)) · \(CalendarCountdownLogic.formatCountdown(to: event.startDate, now: Date()))")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            if event.meetingURL != nil {
                Button("Join") {
                    module.joinMeeting(event)
                }
                .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.amber, isProminent: true))
            }
        }
    }
}

private struct CalendarHomeCardView: View {
    let module: CalendarModule

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            NotchCardHeader("Calendar", icon: "calendar.badge.clock", tint: NotchTheme.amber)

            if !module.isAuthorized {
                Spacer(minLength: 2)
                Text(module.isDenied
                    ? "Calendar access is denied in System Settings."
                    : "Show upcoming meeting countdowns in the notch.")
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(module.isDenied ? "Open Settings" : "Connect Calendar") {
                    if module.isDenied {
                        module.openSystemSettings()
                    } else {
                        module.requestAccess()
                    }
                }
                .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.amber, isProminent: true))
            } else if module.upcomingEvents.isEmpty {
                Spacer(minLength: 4)
                Text("No upcoming events in the next 24h.")
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.textSecondary)
            } else {
                ForEach(module.upcomingEvents.prefix(2)) { event in
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(event.title)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Text(event.isAllDay ? "All day" : Self.timeFormatter.string(from: event.startDate))
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(NotchTheme.textSecondary)
                        }
                        Spacer(minLength: 4)
                        if event.meetingURL != nil {
                            Button("Join") {
                                module.joinMeeting(event)
                            }
                            .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.amber, isProminent: true))
                        }
                    }
                }
            }
        }
    }
}

private struct CalendarSettingsView: View {
    @Bindable var module: CalendarModule

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NotchCardHeader("Calendar Live Activity", icon: "calendar.badge.clock", tint: NotchTheme.amber)

            HStack {
                Text("Show countdown before event")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Picker("", selection: $module.leadTimeMinutes) {
                    Text("5 min").tag(5)
                    Text("10 min").tag(10)
                    Text("15 min").tag(15)
                    Text("30 min").tag(30)
                }
                .labelsHidden()
                .frame(width: 110)
            }

            if !module.isAuthorized {
                HStack {
                    Text(module.isDenied ? "Permission denied in macOS Settings" : "Calendar access not granted yet")
                        .font(.system(size: 10.5))
                        .foregroundStyle(NotchTheme.textSecondary)
                    Spacer()
                    Button(module.isDenied ? "Open Settings" : "Grant Access") {
                        if module.isDenied {
                            module.openSystemSettings()
                        } else {
                            module.requestAccess()
                        }
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.amber, isProminent: true))
                }
            }
        }
    }
}
