import Foundation
import Testing
@testable import PomodoroModule

@Suite("PomodoroModule Tests")
struct PomodoroModuleTests {
    @Test("Wall-clock timer counts down accurately and increments completed sessions")
    @MainActor
    func wallClockCountdown() {
        let module = PomodoroModule()
        module.startPreset(minutes: 1, mode: .focus)
        #expect(module.isRunning)
        #expect(PomodoroModule.formatClock(65) == "01:05")

        module.tick(now: Date().addingTimeInterval(65))
        #expect(!module.isRunning)
        #expect(module.completedSessionsToday == 1)
    }

    @Test("Switching from Focus timer to Stopwatch resets displayedSeconds immediately")
    @MainActor
    func stopwatchResetsDisplayedSeconds() {
        let module = PomodoroModule()
        module.startPreset(minutes: 25, mode: .focus)
        #expect(module.displayedSeconds == 25 * 60)

        module.startStopwatch()
        #expect(module.mode == .stopwatch)
        #expect(module.displayedSeconds == 0)
        #expect(PomodoroModule.formatClock(0.2, roundUp: false) == "00:00")
    }
}
