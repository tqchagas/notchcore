import AppKit
import Foundation
import NotchCoreKit
import SwiftUI

public struct StagedScreenshot: Identifiable, Equatable, Sendable {
    public let id: String
    public let url: URL
    public let createdAt: Date

    public init(url: URL, createdAt: Date = Date()) {
        self.id = url.path
        self.url = url
        self.createdAt = createdAt
    }
}

@MainActor
@Observable
public final class ScreenshotShelfModule: NotchTabProvider, ToastProvider {
    public let id = "screenshot-shelf"
    public let displayName = "Screenshot Shelf"
    public let iconSystemName = "camera.viewfinder"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let tabID = "shelf"
    public let tabTitle = "Shelf"
    public let tabIcon = "camera.viewfinder"
    public let defaultTabOrder = 35
    public let requiresKeyFocus = false

    public private(set) var screenshots: [StagedScreenshot] = []
    public var onRequestCollapse: (() -> Void)?

    @ObservationIgnored private var watchTask: Task<Void, Never>?
    @ObservationIgnored private var knownPaths: Set<String> = []
    @ObservationIgnored private var pinnedPanels: [String: NSPanel] = [:]
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init() {
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        scanFolder(emitToastForNew: false)

        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1.5))
                guard !Task.isCancelled, let self else { break }
                self.scanFolder(emitToastForNew: true)
            }
        }
    }

    public func stop() async {
        watchTask?.cancel()
        watchTask = nil
        for panel in pinnedPanels.values {
            panel.close()
        }
        pinnedPanels.removeAll()
        state = .stopped
    }

    public func captureInteractiveScreenshot() {
        NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
        onRequestCollapse?()
        let folder = screenshotDirectory()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let filename = "NotchCore-\(formatter.string(from: Date())).png"
        let targetURL = folder.appendingPathComponent(filename)

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.16) {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = ["-i", "-x", targetURL.path]
            try? proc.run()
            proc.waitUntilExit()
            if proc.terminationStatus == 0, FileManager.default.fileExists(atPath: targetURL.path) {
                Task { @MainActor [weak self] in
                    if let img = NSImage(contentsOf: targetURL) {
                        let pb = NSPasteboard.general
                        pb.clearContents()
                        pb.writeObjects([img])
                    }
                    self?.scanFolder(emitToastForNew: true)
                }
            }
        }
    }

    public func copyToClipboard(_ item: StagedScreenshot) {
        guard let img = NSImage(contentsOf: item.url) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([img])
        toastContinuation?.yield(NotchToast(
            title: "Screenshot copied",
            subtitle: item.url.lastPathComponent,
            iconSystemName: "doc.on.doc.fill",
            accentColorName: "blue",
            targetTabID: tabID,
            duration: 2.0
        ))
    }

    public func pinFloating(_ item: StagedScreenshot) {
        if let existing = pinnedPanels[item.id] {
            existing.orderFrontRegardless()
            return
        }
        guard let img = NSImage(contentsOf: item.url) else { return }
        let aspect = img.size.height > 0 ? (img.size.width / img.size.height) : 1.5
        let w: CGFloat = min(460, max(240, img.size.width * 0.5))
        let h: CGFloat = min(380, max(160, w / aspect))

        let panel = NSPanel(
            contentRect: NSRect(x: 160, y: 160, width: w, height: h),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = item.url.lastPathComponent
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView:
            Image(nsImage: img)
                .resizable()
                .scaledToFit()
                .background(Color.black)
        )
        panel.center()
        panel.orderFrontRegardless()
        pinnedPanels[item.id] = panel
    }

    public func revealInFinder(_ item: StagedScreenshot) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    public func removeFromShelf(_ item: StagedScreenshot) {
        screenshots.removeAll { $0.id == item.id }
        pinnedPanels[item.id]?.close()
        pinnedPanels.removeValue(forKey: item.id)
    }

    private func screenshotDirectory() -> URL {
        if let defaults = UserDefaults(suiteName: "com.apple.screencapture"),
           let custom = defaults.string(forKey: "location") {
            let expanded = (custom as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    private func scanFolder(emitToastForNew: Bool) {
        let dir = screenshotDirectory()
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }

        let imageExts: Set<String> = ["png", "jpg", "jpeg", "heic"]
        let matched = urls.filter { url in
            let ext = url.pathExtension.lowercased()
            guard imageExts.contains(ext) else { return false }
            let name = url.lastPathComponent.lowercased()
            return name.contains("screenshot")
                || name.contains("captura")
                || name.contains("screen shot")
                || name.hasPrefix("notchcore-")
        }

        let sorted: [StagedScreenshot] = matched.compactMap { url in
            let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)
                ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                ?? .distantPast
            return StagedScreenshot(url: url, createdAt: date)
        }
        .sorted { $0.createdAt > $1.createdAt }
        .prefix(16)
        .map { $0 }

        let currentPaths = Set(sorted.map(\.id))
        if emitToastForNew, let newest = sorted.first, !knownPaths.contains(newest.id) {
            toastContinuation?.yield(NotchToast(
                title: "Screenshot staged on Shelf",
                subtitle: "\(newest.url.lastPathComponent) — drag or pin",
                iconSystemName: "camera.viewfinder",
                accentColorName: "blue",
                targetTabID: tabID,
                duration: 3.2
            ))
        }
        knownPaths = currentPaths
        screenshots = sorted
    }

    public func makeTabView() -> AnyView {
        AnyView(ScreenshotShelfTabView(module: self))
    }
}

private struct ScreenshotShelfTabView: View {
    let module: ScreenshotShelfModule

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Label("Screenshot Shelf", systemImage: "camera.viewfinder")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    module.captureInteractiveScreenshot()
                } label: {
                    Label("Capture Area", systemImage: "plus.viewfinder")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)

            if module.screenshots.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 28))
                        .foregroundStyle(.white.opacity(0.45))
                    Text("No recent screenshots staged")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                    Text("Take a screenshot (⌘⇧4) or click Capture Area — drag straight out into any app.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 10)], spacing: 10) {
                        ForEach(module.screenshots) { item in
                            ScreenshotCardView(item: item, module: module)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
            }
        }
    }
}

private struct ScreenshotCardView: View {
    let item: StagedScreenshot
    let module: ScreenshotShelfModule

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let img = NSImage(contentsOf: item.url) {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.08)
                }
            }
            .frame(height: 86)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .onDrag {
                NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
            }

            Text(item.url.lastPathComponent)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.82))
                .lineLimit(1)

            HStack(spacing: 6) {
                Button { module.copyToClipboard(item) } label: {
                    Image(systemName: "doc.on.doc")
                }
                .help("Copy image")

                Button { module.pinFloating(item) } label: {
                    Image(systemName: "pin")
                }
                .help("Float above all apps")

                Button { module.revealInFinder(item) } label: {
                    Image(systemName: "folder")
                }
                .help("Reveal in Finder")

                Spacer()

                Button { module.removeFromShelf(item) } label: {
                    Image(systemName: "xmark")
                }
                .help("Hide from shelf")
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.75))
        }
        .padding(8)
        .background(Color(red: 0.145, green: 0.145, blue: 0.155), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
        }
    }
}
