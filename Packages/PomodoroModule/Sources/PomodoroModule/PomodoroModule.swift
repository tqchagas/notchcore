import AppKit
import Foundation
import NotchCoreKit
import SwiftUI

public enum TimerMode: String, CaseIterable, Sendable {
    case focus = "Focus"
    case shortBreak = "Break"
    case stopwatch = "Stopwatch"
}

@MainActor
@Observable
public final class PomodoroModule: LiveActivityProvider, PeekContentProvider, ToastProvider, HomeCardProvider {
    public let id = "pomodoro"
    public let displayName = "Pomodoro & Stopwatch"
    public let iconSystemName = "timer"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 18
    public let cardSize: HomeCardSize = .compact

    public var mode: TimerMode = .focus
    public private(set) var isRunning: Bool = false
    public private(set) var displayedSeconds: TimeInterval = 25 * 60
    public private(set) var completedSessionsToday: Int = 0
    public var lastConfiguredDuration: TimeInterval = 25 * 60

    @ObservationIgnored private var targetEndDate: Date?
    @ObservationIgnored private var stopwatchStartDate: Date?
    @ObservationIgnored private var stopwatchAccumulated: TimeInterval = 0
    @ObservationIgnored private var sessionCountDay: Date = Calendar.current.startOfDay(for: Date())
    @ObservationIgnored private nonisolated(unsafe) var tickTask: Task<Void, Never>?

    @ObservationIgnored private var activitiesContinuation: AsyncStream<[LiveActivityItem]>.Continuation?
    @ObservationIgnored public let activitiesStream: AsyncStream<[LiveActivityItem]>
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init() {
        let act = AsyncStream.makeStream(of: [LiveActivityItem].self)
        self.activitiesStream = act.stream
        self.activitiesContinuation = act.continuation
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
    }

    deinit {
        tickTask?.cancel()
    }

    public func start() async {
        state = .running
    }

    public func stop() async {
        tickTask?.cancel()
        tickTask = nil
        isRunning = false
        state = .stopped
        activitiesContinuation?.yield([])
    }

    public func startPreset(minutes: Int, mode: TimerMode) {
        self.mode = mode
        let secs = TimeInterval(max(1, minutes) * 60)
        self.lastConfiguredDuration = secs
        self.displayedSeconds = secs
        self.targetEndDate = Date().addingTimeInterval(secs)
        self.isRunning = true
        startTickLoop()
        publishLiveActivity()
    }

    public func startStopwatch() {
        if mode == .stopwatch && isRunning {
            return
        }
        if mode != .stopwatch {
            targetEndDate = nil
            stopwatchAccumulated = 0
        }
        mode = .stopwatch
        stopwatchStartDate = Date()
        displayedSeconds = stopwatchAccumulated
        isRunning = true
        startTickLoop()
        publishLiveActivity()
    }

    public func togglePauseResume() {
        if isRunning {
            if mode == .stopwatch, let start = stopwatchStartDate {
                stopwatchAccumulated += Date().timeIntervalSince(start)
                stopwatchStartDate = nil
            } else if let end = targetEndDate {
                displayedSeconds = max(0, end.timeIntervalSinceNow)
                targetEndDate = nil
            }
            isRunning = false
            tickTask?.cancel()
            tickTask = nil
        } else {
            if mode == .stopwatch {
                stopwatchStartDate = Date()
            } else {
                let remaining = displayedSeconds > 0 ? displayedSeconds : lastConfiguredDuration
                targetEndDate = Date().addingTimeInterval(remaining)
            }
            isRunning = true
            startTickLoop()
        }
        publishLiveActivity()
    }

    public func reset() {
        tickTask?.cancel()
        tickTask = nil
        isRunning = false
        targetEndDate = nil
        stopwatchStartDate = nil
        stopwatchAccumulated = 0
        displayedSeconds = mode == .stopwatch ? 0 : lastConfiguredDuration
        activitiesContinuation?.yield([])
    }

    public func tick(now: Date = Date()) {
        guard isRunning else { return }
        if mode == .stopwatch {
            let live = stopwatchStartDate.map { now.timeIntervalSince($0) } ?? 0
            displayedSeconds = stopwatchAccumulated + live
            publishLiveActivity()
            return
        }

        guard let end = targetEndDate else { return }
        let remaining = end.timeIntervalSince(now)
        if remaining <= 0 {
            displayedSeconds = 0
            isRunning = false
            targetEndDate = nil
            tickTask?.cancel()
            tickTask = nil
            if mode == .focus {
                let today = Calendar.current.startOfDay(for: now)
                if today != sessionCountDay {
                    sessionCountDay = today
                    completedSessionsToday = 0
                }
                completedSessionsToday += 1
            }
            NSSound(named: "Glass")?.play()
            toastContinuation?.yield(NotchToast(
                title: "\(mode.rawValue) finished!",
                subtitle: "Sessions today: \(completedSessionsToday) · tap to repeat",
                iconSystemName: "timer",
                accentColorName: "orange",
                targetTabID: "home",
                duration: 4.0
            ))
            activitiesContinuation?.yield([])
        } else {
            displayedSeconds = remaining
            publishLiveActivity()
        }
    }

    public static func formatClock(_ seconds: TimeInterval, roundUp: Bool = true) -> String {
        let total = max(0, Int(roundUp ? ceil(seconds) : floor(seconds)))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func startTickLoop() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { break }
                self?.tick()
            }
        }
    }

    private func publishLiveActivity() {
        let hasPausedProgress = (mode == .stopwatch && displayedSeconds > 0)
            || (mode != .stopwatch && displayedSeconds > 0 && displayedSeconds < lastConfiguredDuration)
        guard isRunning || hasPausedProgress else {
            activitiesContinuation?.yield([])
            return
        }
        activitiesContinuation?.yield([
            LiveActivityItem(
                id: "pomodoro-timer",
                moduleID: id,
                title: mode.rawValue,
                subtitle: Self.formatClock(displayedSeconds, roundUp: mode != .stopwatch),
                iconSystemName: "timer",
                accentColorName: "orange",
                priority: .runningShell,
                isAnimated: isRunning,
                compactTitleHidden: true
            )
        ])
    }

    public func makePeekView(for activityID: String) -> AnyView? {
        AnyView(
            HStack(spacing: 10) {
                Image(systemName: "timer")
                    .foregroundStyle(.orange)
                Text(mode.rawValue)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Text(Self.formatClock(displayedSeconds))
                    .font(.caption.monospaced().weight(.bold))
                    .foregroundStyle(.orange)
                Spacer()
                Button(isRunning ? "Pause" : "Resume") {
                    self.togglePauseResume()
                }
                .controlSize(.mini)
                Button("Reset") {
                    self.reset()
                }
                .controlSize(.mini)
            }
        )
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(PomodoroHomeCardView(module: self))
    }
}

private struct PomodoroHomeCardView: View {
    @Environment(\.notchAccent) private var accentPreset
    let module: PomodoroModule

    var body: some View {
        let accent = NotchTheme.accent(for: accentPreset)
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Focus", icon: "timer", tint: accent) {
                if module.completedSessionsToday > 0 {
                    NotchMicroBadge("\(module.completedSessionsToday) done", tint: accent)
                }
            }

            Text(PomodoroModule.formatClock(module.displayedSeconds, roundUp: module.mode != .stopwatch))
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(accent)
                .contentTransition(.numericText())

            Spacer(minLength: 2)

            HStack(spacing: 5) {
                Button("25m") { module.startPreset(minutes: 25, mode: .focus) }
                    .buttonStyle(NotchPillButtonStyle())
                Button("5m") { module.startPreset(minutes: 5, mode: .shortBreak) }
                    .buttonStyle(NotchPillButtonStyle())
                Button("SW") { module.startStopwatch() }
                    .buttonStyle(NotchPillButtonStyle())
                Spacer(minLength: 2)
                Button {
                    module.togglePauseResume()
                } label: {
                    Image(systemName: module.isRunning ? "pause.fill" : "play.fill")
                }
                .buttonStyle(NotchPillButtonStyle(tint: accent, isProminent: module.isRunning))

                Button {
                    module.reset()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(NotchPillButtonStyle())
            }
        }
    }
}
