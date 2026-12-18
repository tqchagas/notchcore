import Foundation
import Testing
@testable import KeepAwakeModule

@Suite("KeepAwakeModule Tests")
struct KeepAwakeModuleTests {
    @Test("Timed Keep Awake auto-disables when deadline passes")
    @MainActor
    func timedAutoDisable() {
        let module = KeepAwakeModule()
        let future = Date().addingTimeInterval(120)
        module.enable(until: future)
        #expect(module.isActive)
        #expect(KeepAwakeModule.formatRemaining(3720) == "1h 2m")

        module.tick(now: future.addingTimeInterval(5))
        #expect(!module.isActive)
    }
}
