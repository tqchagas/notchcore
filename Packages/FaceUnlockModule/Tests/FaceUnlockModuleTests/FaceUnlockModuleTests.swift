import Foundation
import Testing
@testable import FaceUnlockModule

@Suite("FaceUnlockModule Tests")
struct FaceUnlockModuleTests {
    @Test("FaceLivenessEvaluator rejects static frames and verifies natural blink/pose delta")
    func livenessRejectsStaticAndAcceptsMotion() {
        var evaluator = FaceLivenessEvaluator(maxDistanceThreshold: 0.6, minFramesRequired: 3, minBlinkDelta: 0.08, minPoseDeltaRadians: 0.03)

        // 10 identical frames -> rejected as static
        for _ in 0..<9 {
            let decision = evaluator.ingest(FaceFrameObservation(featureDistance: 0.25, eyeAspectRatio: 0.30, yawRadians: 0.0, pitchRadians: 0.0))
            #expect(decision == .pending)
        }
        let tenth = evaluator.ingest(FaceFrameObservation(featureDistance: 0.25, eyeAspectRatio: 0.30, yawRadians: 0.0, pitchRadians: 0.0))
        #expect(tenth == .rejected(reason: "Liveness check failed (static face)."))

        // Blink delta -> verified
        evaluator.reset()
        #expect(evaluator.ingest(FaceFrameObservation(featureDistance: 0.2, eyeAspectRatio: 0.30, yawRadians: 0, pitchRadians: 0)) == .pending)
        #expect(evaluator.ingest(FaceFrameObservation(featureDistance: 0.2, eyeAspectRatio: 0.14, yawRadians: 0, pitchRadians: 0)) == .pending)
        #expect(evaluator.ingest(FaceFrameObservation(featureDistance: 0.2, eyeAspectRatio: 0.29, yawRadians: 0, pitchRadians: 0)) == .verified)
    }

    @Test("FaceUnlockGuard enforces manual lock grace period and failure cooldown")
    func gracePeriodAndCooldown() {
        var guardState = FaceUnlockGuard(manualLockGracePeriod: 5.0, maxConsecutiveFailures: 3, cooldownDuration: 15.0)
        let t0 = Date()
        guardState.recordLock(at: t0)

        #expect(!guardState.canAttemptUnlock(at: t0.addingTimeInterval(2.0)))
        #expect(guardState.canAttemptUnlock(at: t0.addingTimeInterval(6.0)))

        let t1 = t0.addingTimeInterval(10.0)
        guardState.recordFailure(at: t1)
        guardState.recordFailure(at: t1)
        guardState.recordFailure(at: t1)
        #expect(!guardState.canAttemptUnlock(at: t1.addingTimeInterval(5.0)))
        #expect(guardState.canAttemptUnlock(at: t1.addingTimeInterval(16.0)))
    }
}
