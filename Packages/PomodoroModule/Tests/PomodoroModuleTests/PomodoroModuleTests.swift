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
}
