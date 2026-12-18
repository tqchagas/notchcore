import Foundation

public struct FaceFrameObservation: Equatable, Sendable {
    public let featureDistance: Float
    public let eyeAspectRatio: Double
    public let yawRadians: Double
    public let pitchRadians: Double
    public let timestamp: Date

    public init(
        featureDistance: Float,
        eyeAspectRatio: Double,
        yawRadians: Double,
        pitchRadians: Double,
        timestamp: Date = Date()
    ) {
        self.featureDistance = featureDistance
        self.eyeAspectRatio = eyeAspectRatio
        self.yawRadians = yawRadians
        self.pitchRadians = pitchRadians
        self.timestamp = timestamp
    }
}

public enum FaceMatchDecision: Equatable, Sendable {
    case pending
    case verified
    case rejected(reason: String)
}

public struct FaceLivenessEvaluator: Sendable {
    public let maxDistanceThreshold: Float
    public let minFramesRequired: Int
    public let minBlinkDelta: Double
    public let minPoseDeltaRadians: Double

    private var frames: [FaceFrameObservation] = []

    public init(
        maxDistanceThreshold: Float = 0.65,
        minFramesRequired: Int = 3,
        minBlinkDelta: Double = 0.08,
        minPoseDeltaRadians: Double = 0.03
    ) {
        self.maxDistanceThreshold = maxDistanceThreshold
        self.minFramesRequired = max(2, minFramesRequired)
        self.minBlinkDelta = minBlinkDelta
        self.minPoseDeltaRadians = minPoseDeltaRadians
    }

    public mutating func reset() {
        frames.removeAll()
    }

    public mutating func ingest(_ frame: FaceFrameObservation) -> FaceMatchDecision {
        guard frame.featureDistance <= maxDistanceThreshold else {
            return .pending
        }

        frames.append(frame)
        if frames.count > 12 {
            frames.removeFirst(frames.count - 12)
        }

        guard frames.count >= minFramesRequired else {
            return .pending
        }

        let ears = frames.map(\.eyeAspectRatio)
        let yaws = frames.map(\.yawRadians)
        let pitches = frames.map(\.pitchRadians)

        let earDelta = (ears.max() ?? 0) - (ears.min() ?? 0)
        let yawDelta = (yaws.max() ?? 0) - (yaws.min() ?? 0)
        let pitchDelta = (pitches.max() ?? 0) - (pitches.min() ?? 0)

        if earDelta >= minBlinkDelta || yawDelta >= minPoseDeltaRadians || pitchDelta >= minPoseDeltaRadians {
            return .verified
        }

        if frames.count >= 10 {
            return .rejected(reason: "Liveness check failed (static face).")
        }
        return .pending
    }
}

public struct FaceUnlockGuard: Sendable {
    public let manualLockGracePeriod: TimeInterval
    public let maxConsecutiveFailures: Int
    public let cooldownDuration: TimeInterval

    public private(set) var lastLockTimestamp: Date?
    public private(set) var consecutiveFailures: Int = 0
    public private(set) var cooldownUntil: Date?

    public init(
        manualLockGracePeriod: TimeInterval = 5.0,
        maxConsecutiveFailures: Int = 3,
        cooldownDuration: TimeInterval = 15.0
    ) {
        self.manualLockGracePeriod = manualLockGracePeriod
        self.maxConsecutiveFailures = maxConsecutiveFailures
        self.cooldownDuration = cooldownDuration
    }

    public mutating func recordLock(at date: Date = Date()) {
        lastLockTimestamp = date
    }

    public func canAttemptUnlock(at now: Date = Date()) -> Bool {
        if let cooldownUntil, now < cooldownUntil {
            return false
        }
        if let lastLockTimestamp, now.timeIntervalSince(lastLockTimestamp) < manualLockGracePeriod {
            return false
        }
        return true
    }

    public mutating func recordFailure(at now: Date = Date()) {
        consecutiveFailures += 1
        if consecutiveFailures >= maxConsecutiveFailures {
            cooldownUntil = now.addingTimeInterval(cooldownDuration)
            consecutiveFailures = 0
        }
    }

    public mutating func recordSuccess() {
        consecutiveFailures = 0
        cooldownUntil = nil
    }
}
