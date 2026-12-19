import Foundation
import IOKit.pwr_mgt
import NotchCoreKit
import SwiftUI

public enum KeepAwakeMode: Equatable, Sendable {
    case off
    case indefinite
    case until(Date)
}

@MainActor
@Observable
public final class KeepAwakeModule: LiveActivityProvider, PeekContentProvider, ToastProvider, HeaderQuickActionProvider, HomeCardProvider {
    public let id = "keep-awake"
    public let displayName = "Keep Awake (Caffeine)"
    public let iconSystemName = "cup.and.saucer.fill"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let defaultCardOrder = 19
    public let cardSize: HomeCardSize = .compact
    public let headerActionOrder = 10

    public func currentHeaderAction() -> HeaderQuickAction {
        HeaderQuickAction(
            id: "hdr-keep-awake",
            iconSystemName: isActive ? "cup.and.saucer.fill" : "cup.and.saucer",
            helpText: isActive ? "Keep Awake On (\(remainingText ?? "∞")) — click to turn off" : "Keep Awake (Caffeine)",
            isActive: isActive,
            activeAccentName: "orange"
        ) { [weak self] in
            self?.toggleIndefinite()
        }
    }

    public private(set) var mode: KeepAwakeMode = .off
    public private(set) var remainingText: String?
    public var customUntilDate: Date = Date().addingTimeInterval(3600)

    public var isActive: Bool {
        mode != .off
    }

    @ObservationIgnored private nonisolated(unsafe) var assertionID: IOPMAssertionID = 0
    @ObservationIgnored private nonisolated(unsafe) var hasAssertion: Bool = false
    @ObservationIgnored private nonisolated(unsafe) var countdownTask: Task<Void, Never>?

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
        countdownTask?.cancel()
        if hasAssertion {
            IOPMAssertionRelease(assertionID)
        }
    }

    public func start() async {
        state = .running
    }

    public func stop() async {
        disable(emitToast: false)
        state = .stopped
    }

    public func toggleIndefinite() {
        if isActive {
            disable(emitToast: true)
        } else {
            enableIndefinitely()
        }
    }

    public func enableIndefinitely() {
        guard acquireAssertion() else {
            toastContinuation?.yield(NotchToast(
                title: "Keep Awake unavailable",
                subtitle: "Could not create macOS power assertion",
                iconSystemName: "exclamationmark.triangle.fill",
                accentColorName: "red",
                targetTabID: "home",
                duration: 2.5
            ))
            return
        }
        countdownTask?.cancel()
        countdownTask = nil
        mode = .indefinite
        remainingText = "∞"
        publishActivity()
        toastContinuation?.yield(NotchToast(
            title: "Keep Awake enabled",
            subtitle: "Mac will stay awake indefinitely",
            iconSystemName: "cup.and.saucer.fill",
            accentColorName: "orange",
            targetTabID: "home",
            duration: 2.4
        ))
    }

    public func enable(forMinutes minutes: Int) {
        let target = Date().addingTimeInterval(TimeInterval(max(1, minutes) * 60))
        enable(until: target)
    }

    public func enable(until targetDate: Date) {
        guard targetDate > Date() else {
            disable(emitToast: false)
            return
        }
        guard acquireAssertion() else {
            toastContinuation?.yield(NotchToast(
                title: "Keep Awake unavailable",
                subtitle: "Could not create macOS power assertion",
                iconSystemName: "exclamationmark.triangle.fill",
                accentColorName: "red",
                targetTabID: "home",
                duration: 2.5
            ))
            return
        }
        mode = .until(targetDate)
        updateRemainingText(now: Date())
        publishActivity()

        let formatter = DateFormatter()
        formatter.timeStyle = .short
        toastContinuation?.yield(NotchToast(
            title: "Keep Awake enabled",
            subtitle: "Active until \(formatter.string(from: targetDate))",
            iconSystemName: "cup.and.saucer.fill",
            accentColorName: "orange",
            targetTabID: "home",
            duration: 2.6
        ))

        countdownTask?.cancel()
        countdownTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self else { break }
                self.tick(now: Date())
            }
        }
    }

    public func disable(emitToast: Bool = true) {
        countdownTask?.cancel()
        countdownTask = nil
        releaseAssertion()
        let wasActive = isActive
        mode = .off
        remainingText = nil
        activitiesContinuation?.yield([])
        if emitToast && wasActive {
            toastContinuation?.yield(NotchToast(
                title: "Keep Awake disabled",
                subtitle: "Normal sleep restored",
                iconSystemName: "moon.zzz.fill",
                accentColorName: "blue",
                targetTabID: "home",
                duration: 2.0
            ))
        }
    }

    public func tick(now: Date = Date()) {
        guard case .until(let target) = mode else { return }
        if now >= target {
            disable(emitToast: true)
            return
        }
        updateRemainingText(now: now)
        publishActivity()
    }

    public static func formatRemaining(_ seconds: TimeInterval) -> String {
        let mins = max(1, Int(ceil(seconds / 60)))
        if mins >= 60 {
            return "\(mins / 60)h \(mins % 60)m"
        }
        return "\(mins)m"
    }

    private func updateRemainingText(now: Date) {
        switch mode {
        case .off:
            remainingText = nil
        case .indefinite:
            remainingText = "∞"
        case .until(let target):
            remainingText = Self.formatRemaining(target.timeIntervalSince(now))
        }
    }

    @discardableResult
    private func acquireAssertion() -> Bool {
        if hasAssertion { return true }
        var id: IOPMAssertionID = 0
        let reason = "NotchCore Keep Awake active" as CFString
        let status = IOPMAssertionCreateWithName(
            kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason,
            &id
        )
        if status == kIOReturnSuccess {
            assertionID = id
            hasAssertion = true
            return true
        }
        return false
    }

    private func releaseAssertion() {
        guard hasAssertion else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
        hasAssertion = false
    }

    private func publishActivity() {
        guard isActive else {
            activitiesContinuation?.yield([])
            return
        }
        activitiesContinuation?.yield([
            LiveActivityItem(
                id: "keep-awake-pill",
                moduleID: id,
                title: "Awake",
                subtitle: remainingText,
                iconSystemName: "cup.and.saucer.fill",
                accentColorName: "orange",
                priority: .runningShell,
                isAnimated: false
            )
        ])
    }

    public func makePeekView(for activityID: String) -> AnyView? {
        AnyView(
            HStack(spacing: 10) {
                Image(systemName: "cup.and.saucer.fill")
                    .foregroundStyle(.orange)
                Text("Keep Awake (\(remainingText ?? "On"))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button("Turn Off") {
                    self.disable(emitToast: true)
                }
                .controlSize(.mini)
            }
        )
    }

    public func makeHomeCardView() -> AnyView {
        AnyView(KeepAwakeHomeCardView(module: self))
    }
}

private struct KeepAwakeHomeCardView: View {
    @Bindable var module: KeepAwakeModule

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Keep Awake", icon: "cup.and.saucer.fill", tint: module.isActive ? NotchTheme.amber : NotchTheme.textSecondary) {
                Button(module.isActive ? (module.remainingText ?? "On") : "Off") {
                    module.toggleIndefinite()
                }
                .buttonStyle(NotchPillButtonStyle(tint: module.isActive ? NotchTheme.amber : nil, isProminent: module.isActive))
            }

            Text(module.isActive ? "Display & Mac staying awake" : "Normal macOS sleep")
                .font(.system(size: 11))
                .foregroundStyle(NotchTheme.textSecondary)

            Spacer(minLength: 2)

            HStack(spacing: 5) {
                Button("15m") { module.enable(forMinutes: 15) }
                Button("30m") { module.enable(forMinutes: 30) }
                Button("1h") { module.enable(forMinutes: 60) }
                Button("∞") { module.enableIndefinitely() }
            }
            .buttonStyle(NotchPillButtonStyle())
        }
    }
}
