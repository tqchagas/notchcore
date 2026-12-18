import AppKit
@preconcurrency import AVFoundation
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

    @ObservationIgnored private var lockObserver: NSObjectProtocol?
    @ObservationIgnored private var unlockObserver: NSObjectProtocol?
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?

    @ObservationIgnored private var captureSession: AVCaptureSession?
    @ObservationIgnored private var timeoutTask: Task<Void, Never>?
    @ObservationIgnored private let videoQueue = DispatchQueue(label: "com.notchcore.faceunlock.video", qos: .userInitiated)
    @ObservationIgnored private var enrolledPrints: [VNFeaturePrintObservation] = []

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
        isEnrolling = true
        enrollmentProgress = 0
        enrolledPrints = []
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

    private func persistEnrolledPrints() {
        guard let data = try? NSKeyedArchiver.archivedData(withRootObject: enrolledPrints, requiringSecureCoding: true) else {
            return
        }
        try? keychain.setData(data, account: Self.printsAccount)
        isEnrolled = !enrolledPrints.isEmpty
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
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let landmarksReq = VNDetectFaceLandmarksRequest()
        let featureReq = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: pixelBuffer, orientation: .up, options: [:])
        try? handler.perform([landmarksReq, featureReq])

        guard let face = landmarksReq.results?.first,
              let fp = featureReq.results?.first else {
            return
        }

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
            enrolledPrints.append(featurePrint)
            enrollmentProgress = enrolledPrints.count
            if enrolledPrints.count >= 5 {
                persistEnrolledPrints()
                isEnrolling = false
                statusMessage = "Face enrolled (5 samples saved in Keychain)."
                stopCamera()
            }
            return
        }

        guard isScreenLocked, !enrolledPrints.isEmpty else { return }
        var minDist: Float = .greatestFiniteMagnitude
        for enrolled in enrolledPrints {
            var d: Float = .greatestFiniteMagnitude
            try? enrolled.computeDistance(&d, to: featurePrint)
            minDist = min(minDist, d)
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
            Task {
                if let pwd = try? keychain.getString(account: Self.passwordAccount), !pwd.isEmpty {
                    let res = await unlockDriver.submitPassword(pwd)
                    if case .blocked(let msg) = res {
                        self.statusMessage = msg
                    }
                }
            }
        }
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
