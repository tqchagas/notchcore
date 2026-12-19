import AppKit
@preconcurrency import AVFoundation
import CoreImage
import Foundation
import NotchCoreKit
import SwiftUI
@preconcurrency import Vision

@MainActor
@Observable
public final class FaceUnlockModule: NSObject, SettingsSectionProvider {
    public let id = "face-unlock"
    public let displayName = "Face Unlock"
    public let iconSystemName = "faceid"
    public let requiredPermissions: [PermissionKind] = [.camera, .accessibility]
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = false // Opt-in until enrolled

    public let settingsOrder = 60

    public private(set) var isEnrolled: Bool = false
    public private(set) var enrollmentProgress: Int = 0
    public private(set) var isEnrolling: Bool = false
    public private(set) var statusMessage: String?

    @ObservationIgnored private let keychain: KeychainStore
    @ObservationIgnored private let permissions: PermissionCenter
    @ObservationIgnored private let unlockDriver: any ScreenUnlockDriver
    @ObservationIgnored private var unlockGuard = FaceUnlockGuard()
    @ObservationIgnored private var liveness = FaceLivenessEvaluator()
    @ObservationIgnored private var isScreenLocked = false

    @ObservationIgnored private nonisolated(unsafe) var lockObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var unlockObserver: NSObjectProtocol?
    @ObservationIgnored private nonisolated(unsafe) var wakeObserver: NSObjectProtocol?

    @ObservationIgnored private nonisolated(unsafe) var captureSession: AVCaptureSession?
    @ObservationIgnored private nonisolated(unsafe) var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private let videoQueue = DispatchQueue(label: "com.notchcore.faceunlock.video", qos: .userInitiated)
    @ObservationIgnored private nonisolated(unsafe) var lastProcessedFrameTime: CFAbsoluteTime = 0
    @ObservationIgnored private var enrolledPrints: [VNFeaturePrintObservation] = []
    @ObservationIgnored private var pendingEnrollmentPrints: [VNFeaturePrintObservation] = []

    private static let printsAccount = "faceunlock.featureprints"
    private static let passwordAccount = "faceunlock.loginpassword"

    public init(
        keychain: KeychainStore,
        permissions: PermissionCenter,
        unlockDriver: (any ScreenUnlockDriver)? = nil
    ) {
        self.keychain = keychain
        self.permissions = permissions
        self.unlockDriver = unlockDriver ?? UserSpaceCGEventUnlockDriver()
        super.init()
        loadEnrolledPrints()
    }

    deinit {
        timeoutTask?.cancel()
        let dist = DistributedNotificationCenter.default()
        if let lockObserver { dist.removeObserver(lockObserver) }
        if let unlockObserver { dist.removeObserver(unlockObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let session = captureSession {
            videoQueue.async {
                session.stopRunning()
            }
        }
    }

    public func start() async {
        guard state != .running else { return }
        permissions.refresh()
        if !permissions.cameraAuthorized {
            state = .needsPermission(.camera)
            return
        }
        state = .running

        let dist = DistributedNotificationCenter.default()
        lockObserver = dist.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isScreenLocked = true
                self?.unlockGuard.recordLock()
            }
        }
        unlockObserver = dist.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isScreenLocked = false
                self?.stopCamera()
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.handleScreenWake()
            }
        }
    }

    public func stop() async {
        stopCamera()
        let dist = DistributedNotificationCenter.default()
        if let lockObserver { dist.removeObserver(lockObserver) }
        if let unlockObserver { dist.removeObserver(unlockObserver) }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        lockObserver = nil
        unlockObserver = nil
        wakeObserver = nil
        state = .stopped
    }

    public func saveLoginPassword(_ password: String) throws {
        try keychain.setString(password, account: Self.passwordAccount)
        statusMessage = "Password saved in Keychain."
    }

    public func clearEnrollment() throws {
        try keychain.delete(account: Self.printsAccount)
        try keychain.delete(account: Self.passwordAccount)
        enrolledPrints = []
        isEnrolled = false
        enrollmentProgress = 0
        statusMessage = "Face Unlock data cleared."
    }

    public func beginEnrollment() async {
        let granted = await permissions.requestCameraAccess()
        guard granted else {
            state = .needsPermission(.camera)
            statusMessage = "Camera permission required."
            return
        }
        if state != .running {
            await start()
        }
        isEnrolling = true
        enrollmentProgress = 0
        pendingEnrollmentPrints = []
        statusMessage = "Look at the camera and move slightly..."
        startCamera(timeoutSeconds: 20)
    }

    private func handleScreenWake() {
        guard isScreenLocked, isEnrolled, unlockGuard.canAttemptUnlock() else { return }
        liveness.reset()
        startCamera(timeoutSeconds: 8)
    }

    private func startCamera(timeoutSeconds: Double) {
        stopCamera()
        let session = AVCaptureSession()
        session.sessionPreset = .medium
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            statusMessage = "No camera available."
            return
        }
        session.addInput(input)

        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: videoQueue)
        if session.canAddOutput(output) {
            session.addOutput(output)
        }

        captureSession = session
        videoQueue.async {
            session.startRunning()
        }

        timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard !Task.isCancelled, let self else { return }
            if self.isEnrolling {
                self.isEnrolling = false
                self.pendingEnrollmentPrints = []
                self.statusMessage = "Enrollment timed out."
            } else {
                self.unlockGuard.recordFailure()
            }
            self.stopCamera()
        }
    }

    private func stopCamera() {
        timeoutTask?.cancel()
        timeoutTask = nil
        if let session = captureSession {
            captureSession = nil
            videoQueue.async {
                session.stopRunning()
            }
        }
    }

    private func loadEnrolledPrints() {
        guard let data = try? keychain.getData(account: Self.printsAccount),
              let prints = try? NSKeyedUnarchiver.unarchivedArrayOfObjects(ofClass: VNFeaturePrintObservation.self, from: data) else {
            isEnrolled = false
            return
        }
        enrolledPrints = prints
        isEnrolled = !prints.isEmpty
    }

    private func persistEnrolledPrints(_ prints: [VNFeaturePrintObservation]) -> Bool {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: prints, requiringSecureCoding: true) else {
            statusMessage = "Failed to archive face prints."
            return false
        }
        do {
            try keychain.setData(data, account: Self.printsAccount)
            enrolledPrints = prints
            isEnrolled = !enrolledPrints.isEmpty
            return true
        } catch {
            statusMessage = "Keychain save failed: \(error.localizedDescription)"
            return false
        }
    }

    public func makeSettingsView() -> AnyView {
        AnyView(FaceUnlockSettingsView(module: self, permissions: permissions))
    }
}

extension FaceUnlockModule: AVCaptureVideoDataOutputSampleBufferDelegate {
    nonisolated public func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        // Throttle Vision inference to ~5 FPS so enrollment samples span real movement and CPU stays low.
        let now = CFAbsoluteTimeGetCurrent()
        guard now - lastProcessedFrameTime >= 0.25 else { return }
        lastProcessedFrameTime = now

        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let landmarksReq = VNDetectFaceLandmarksRequest()
        let detectHandler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try? detectHandler.perform([landmarksReq])

        guard let face = landmarksReq.results?.first else { return }

        // Crop tightly to the detected face bounding box so background/chair does not dominate the feature print.
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let imgExtent = ciImage.extent
        let faceRect = VNImageRectForNormalizedRect(face.boundingBox, Int(imgExtent.width), Int(imgExtent.height))
            .intersection(imgExtent)
        guard !faceRect.isNull, faceRect.width >= 32, faceRect.height >= 32 else { return }
        let croppedFace = ciImage.cropped(to: faceRect)

        let featureReq = VNGenerateImageFeaturePrintRequest()
        featureReq.revision = VNGenerateImageFeaturePrintRequestRevision1
        let featureHandler = VNImageRequestHandler(ciImage: croppedFace, orientation: .up, options: [:])
        try? featureHandler.perform([featureReq])

        guard let fp = featureReq.results?.first else { return }

        let yaw = face.yaw?.doubleValue ?? 0
        let pitch = face.pitch?.doubleValue ?? 0
        let ear = Self.computeEyeAspectRatio(face.landmarks)

        Task { @MainActor [weak self] in
            self?.processVisionFrame(featurePrint: fp, ear: ear, yaw: yaw, pitch: pitch)
        }
    }

    nonisolated private static func computeEyeAspectRatio(_ landmarks: VNFaceLandmarks2D?) -> Double {
        guard let left = landmarks?.leftEye?.normalizedPoints, left.count >= 4 else { return 0.25 }
        let ys = left.map(\.y)
        let xs = left.map(\.x)
        let height = (ys.max() ?? 0) - (ys.min() ?? 0)
        let width = max(0.001, (xs.max() ?? 0) - (xs.min() ?? 0))
        return Double(height / width)
    }

    @MainActor
    private func processVisionFrame(featurePrint: VNFeaturePrintObservation, ear: Double, yaw: Double, pitch: Double) {
        if isEnrolling {
            pendingEnrollmentPrints.append(featurePrint)
            enrollmentProgress = pendingEnrollmentPrints.count
            if pendingEnrollmentPrints.count >= 5 {
                let staged = pendingEnrollmentPrints
                pendingEnrollmentPrints = []
                isEnrolling = false
                if persistEnrolledPrints(staged) {
                    statusMessage = "Face enrolled (5 samples saved in Keychain)."
                }
                stopCamera()
            }
            return
        }

        guard isScreenLocked, !enrolledPrints.isEmpty else { return }
        var minDist: Float = .greatestFiniteMagnitude
        for enrolled in enrolledPrints {
            var d: Float = .greatestFiniteMagnitude
            if (try? enrolled.computeDistance(&d, to: featurePrint)) != nil {
                minDist = min(minDist, d)
            }
        }

        let decision = liveness.ingest(FaceFrameObservation(
            featureDistance: minDist,
            eyeAspectRatio: ear,
            yawRadians: yaw,
            pitchRadians: pitch
        ))

        switch decision {
        case .pending:
            break
        case .rejected(let reason):
            unlockGuard.recordFailure()
            statusMessage = reason
            stopCamera()
        case .verified:
            stopCamera()
            unlockGuard.recordSuccess()
            Task { [weak self] in
                guard let self else { return }
                // Re-verify lock screen state immediately before typing credentials so password can never leak into a focused app.
                guard self.isScreenLocked, Self.isCGSessionLocked() else { return }
                if let pwd = try? self.keychain.getString(account: Self.passwordAccount), !pwd.isEmpty {
                    guard self.isScreenLocked, Self.isCGSessionLocked() else { return }
                    let res = await self.unlockDriver.submitPassword(pwd)
                    if case .blocked(let msg) = res {
                        self.statusMessage = msg
                    }
                }
            }
        }
    }

    private static func isCGSessionLocked() -> Bool {
        guard let dict = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return (dict["CGSSessionScreenIsLocked"] as? Bool) == true
    }
}

private struct FaceUnlockSettingsView: View {
    @Bindable var module: FaceUnlockModule
    let permissions: PermissionCenter
    @State private var password = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Face Unlock (On-Device Vision + Keychain)", icon: "faceid", tint: NotchTheme.green)

            HStack(spacing: 8) {
                NotchMicroBadge(
                    module.isEnrolled ? "Enrolled" : "Not enrolled",
                    tint: module.isEnrolled ? NotchTheme.green : .white
                )
                Spacer()
                Button(module.isEnrolling ? "Enrolling (\(module.enrollmentProgress)/5)..." : "Enroll Face") {
                    Task { await module.beginEnrollment() }
                }
                .disabled(module.isEnrolling)
                .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.green, isProminent: !module.isEnrolled))

                if module.isEnrolled {
                    Button("Clear") {
                        try? module.clearEnrollment()
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.red))
                }
            }

            HStack(spacing: 8) {
                SecureField("macOS Login Password (Keychain)", text: $password)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
                    }
                Button("Save") {
                    try? module.saveLoginPassword(password)
                    password = ""
                }
                .disabled(password.isEmpty)
                .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.blue, isProminent: !password.isEmpty))
            }

            if !permissions.accessibilityAuthorized {
                HStack {
                    Text("Accessibility permission is required to type your password on the lock screen.")
                        .font(.system(size: 11))
                        .foregroundStyle(NotchTheme.amber)
                    Spacer()
                    Button("Grant Accessibility") {
                        permissions.promptAccessibility()
                    }
                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.amber, isProminent: true))
                }
            }

            if let msg = module.statusMessage {
                Text(msg)
                    .font(.system(size: 11))
                    .foregroundStyle(NotchTheme.textSecondary)
            }
        }
    }
}
