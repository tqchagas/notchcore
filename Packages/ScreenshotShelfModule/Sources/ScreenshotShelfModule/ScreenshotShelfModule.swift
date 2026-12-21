import AppKit
import Foundation
import ImageIO
import NotchCoreKit
import SwiftUI

public enum ScreenshotCaptureMode: String, CaseIterable, Identifiable, Sendable {
    case area
    case areaToClipboard
    case window
    case fullScreen
    case delayedFullScreen

    public var id: String { rawValue }
}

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

    @ObservationIgnored private nonisolated(unsafe) var watchTask: Task<Void, Never>?
    @ObservationIgnored private var knownPaths: Set<String> = []
    @ObservationIgnored private var dismissedPaths: Set<String> = []
    @ObservationIgnored private nonisolated(unsafe) var pinnedPanels: [String: NSPanel] = [:]
    @ObservationIgnored private nonisolated(unsafe) var panelCloseObservers: [String: NSObjectProtocol] = [:]
    @ObservationIgnored private nonisolated(unsafe) var activeCaptureProcess: Process?
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init() {
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
    }

    deinit {
        watchTask?.cancel()
        if let proc = activeCaptureProcess, proc.isRunning {
            proc.terminate()
        }
        for obs in panelCloseObservers.values {
            NotificationCenter.default.removeObserver(obs)
        }
        let panels = Array(pinnedPanels.values)
        if !panels.isEmpty {
            if Thread.isMainThread {
                MainActor.assumeIsolated { panels.forEach { $0.close() } }
            } else {
                DispatchQueue.main.async { panels.forEach { $0.close() } }
            }
        }
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        await scanFolderAsync(emitToastForNew: false)

        watchTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2.0))
                guard !Task.isCancelled, let self else { break }
                await self.scanFolderAsync(emitToastForNew: true)
            }
        }
    }

    public func stop() async {
        watchTask?.cancel()
        watchTask = nil
        if let proc = activeCaptureProcess, proc.isRunning {
            proc.terminate()
        }
        activeCaptureProcess = nil
        for obs in panelCloseObservers.values {
            NotificationCenter.default.removeObserver(obs)
        }
        panelCloseObservers.removeAll()
        for panel in pinnedPanels.values {
            panel.close()
        }
        pinnedPanels.removeAll()
        state = .stopped
    }

    public func captureInteractiveScreenshot() {
        capture(.area)
    }

    public func openNativeScreenshotTool() {
        NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
        onRequestCollapse?()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
            let url = URL(fileURLWithPath: "/System/Applications/Utilities/Screenshot.app")
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: config)
        }
    }

    public func refreshNow() {
        Task {
            await scanFolderAsync(emitToastForNew: false)
        }
    }

    public func capture(_ mode: ScreenshotCaptureMode) {
        NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
        onRequestCollapse?()

        let folder = Self.screenshotDirectory()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        let filename = "NotchCore-\(formatter.string(from: Date())).png"
        let targetURL = folder.appendingPathComponent(filename)

        let arguments: [String]
        let savesFile: Bool
        switch mode {
        case .area:
            arguments = ["-i", "-x", targetURL.path]
            savesFile = true
        case .areaToClipboard:
            arguments = ["-i", "-c", "-x"]
            savesFile = false
        case .window:
            arguments = ["-i", "-W", "-x", targetURL.path]
            savesFile = true
        case .fullScreen:
            arguments = ["-x", "-m", targetURL.path]
            savesFile = true
        case .delayedFullScreen:
            arguments = ["-T", "3", "-x", "-m", targetURL.path]
            savesFile = true
        }

        // Wait briefly so the notch collapse finishes cleanly before screencapture starts.
        let launchDelay: TimeInterval = (mode == .fullScreen || mode == .delayedFullScreen) ? 0.28 : 0.18

        DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + launchDelay) { [weak self] in
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            proc.arguments = arguments
            self?.activeCaptureProcess = proc
            do {
                try proc.run()
                proc.waitUntilExit()
                self?.activeCaptureProcess = nil
                guard proc.terminationStatus == 0 else { return }

                if savesFile {
                    guard FileManager.default.fileExists(atPath: targetURL.path) else { return }
                    Task { @MainActor [weak self] in
                        if let img = NSImage(contentsOf: targetURL) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.writeObjects([img])
                        }
                        await self?.scanFolderAsync(emitToastForNew: true)
                    }
                } else {
                    Task { @MainActor [weak self] in
                        self?.toastContinuation?.yield(NotchToast(
                            title: "Screenshot copied to clipboard",
                            subtitle: "Area selection ready to paste (⌘V)",
                            iconSystemName: "doc.on.clipboard.fill",
                            accentColorName: "blue",
                            targetTabID: "clipboard",
                            duration: 2.4
                        ))
                    }
                }
            } catch {
                self?.activeCaptureProcess = nil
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
        panel.isReleasedWhenClosed = false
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

        let itemID = item.id
        panelCloseObservers[itemID] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.pinnedPanels.removeValue(forKey: itemID)
                if let obs = self?.panelCloseObservers.removeValue(forKey: itemID) {
                    NotificationCenter.default.removeObserver(obs)
                }
            }
        }
    }

    public func revealInFinder(_ item: StagedScreenshot) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    public func removeFromShelf(_ item: StagedScreenshot) {
        dismissedPaths.insert(item.id)
        screenshots.removeAll { $0.id == item.id }
        if let obs = panelCloseObservers.removeValue(forKey: item.id) {
            NotificationCenter.default.removeObserver(obs)
        }
        pinnedPanels.removeValue(forKey: item.id)?.close()
    }

    private nonisolated static func screenshotDirectory() -> URL {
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

    private func scanFolderAsync(emitToastForNew: Bool) async {
        let dismissed = dismissedPaths
        let (sorted, allPresent) = await Task.detached(priority: .utility) { () -> ([StagedScreenshot], Set<String>) in
            let dir = Self.screenshotDirectory()
            guard let urls = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.creationDateKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { return ([], []) }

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

            let allIDs = Set(matched.map(\.path))
            let items: [StagedScreenshot] = matched.compactMap { url in
                guard !dismissed.contains(url.path) else { return nil }
                let date = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate)
                    ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
                    ?? .distantPast
                return StagedScreenshot(url: url, createdAt: date)
            }
            .sorted { $0.createdAt > $1.createdAt }
            .prefix(16)
            .map { $0 }
            return (items, allIDs)
        }.value

        // Drop dismissed paths for files that were later deleted from disk.
        dismissedPaths = dismissedPaths.intersection(allPresent)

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
        if screenshots != sorted {
            screenshots = sorted
        }
    }

    public func makeTabView() -> AnyView {
        AnyView(ScreenshotShelfTabView(module: self))
    }
}

private struct ScreenshotShelfTabView: View {
    @Environment(\.notchAccent) private var accentPreset
    let module: ScreenshotShelfModule
    @State private var searchText = ""

    private var filtered: [StagedScreenshot] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return module.screenshots }
        return module.screenshots.filter { $0.url.lastPathComponent.lowercased().contains(q) }
    }

    var body: some View {
        let accent = NotchTheme.accent(for: accentPreset)
        VStack(spacing: 10) {
            // NotchClippy Image 3 top strip: Search pill on left, count + '+' Capture button on right
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchTheme.textSecondary)
                    TextField("Search captures...", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .frame(width: 240)
                .background(Color.white.opacity(0.08), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
                }

                Spacer()

                Text("\(filtered.count)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(NotchTheme.textSecondary)

                Menu {
                    Button {
                        module.capture(.area)
                    } label: {
                        Label("Capture Area (Selection)", systemImage: "viewfinder")
                    }
                    Button {
                        module.capture(.areaToClipboard)
                    } label: {
                        Label("Capture Area to Clipboard", systemImage: "doc.on.clipboard")
                    }
                    Button {
                        module.capture(.window)
                    } label: {
                        Label("Capture Window", systemImage: "macwindow")
                    }
                    Button {
                        module.capture(.fullScreen)
                    } label: {
                        Label("Capture Full Screen", systemImage: "rectangle.dashed")
                    }
                    Button {
                        module.capture(.delayedFullScreen)
                    } label: {
                        Label("Capture Full Screen (3s Delay)", systemImage: "timer")
                    }
                } label: {
                    Label("Capture", systemImage: "plus")
                } primaryAction: {
                    module.capture(.area)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(accent, in: Capsule())
                .foregroundStyle(.black)
                .font(.system(size: 11.5, weight: .semibold))
            }
            .padding(.horizontal, 14)

            if filtered.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 28))
                        .foregroundStyle(NotchTheme.textTertiary)
                    Text("No recent captures staged")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                    Text("Take a screenshot (⌘⇧4) or click + Capture — drag cards straight into any app.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // HORIZONTAL CAPTURE CARDS (NotchClippy Image 3)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 11) {
                        ForEach(filtered) { item in
                            ScreenshotCardView(item: item, module: module)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 12)
                }
            }
        }
    }
}

private final class ScreenshotThumbnailCache: @unchecked Sendable {
    static let shared = ScreenshotThumbnailCache()
    private let cache = NSCache<NSString, NSImage>()
    private let dimsLock = NSLock()
    private var dimsByPath: [String: String] = [:]

    init() {
        cache.countLimit = 48
    }

    func cached(for path: String) -> (NSImage, String)? {
        guard let img = cache.object(forKey: path as NSString) else { return nil }
        dimsLock.lock()
        let dims = dimsByPath[path] ?? "PNG"
        dimsLock.unlock()
        return (img, dims)
    }

    func load(url: URL, maxPixelSize: CGFloat = 380) -> (NSImage, String)? {
        if let existing = cached(for: url.path) { return existing }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        var dims = "PNG"
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let w = props[kCGImagePropertyPixelWidth] as? Int,
           let h = props[kCGImagePropertyPixelHeight] as? Int {
            dims = "\(w) × \(h)"
        }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: url.path as NSString)
        dimsLock.lock()
        dimsByPath[url.path] = dims
        dimsLock.unlock()
        return (image, dims)
    }
}

private struct ScreenshotCardView: View {
    @Environment(\.notchAppearance) private var appearance
    let item: StagedScreenshot
    let module: ScreenshotShelfModule
    @State private var isHovering = false
    @State private var thumbnail: NSImage?
    @State private var dimsText: String = "PNG"

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "photo")
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotchTheme.textSecondary)
                Text("Captures")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(NotchTheme.textSecondary)
                Spacer()
                Button { module.removeFromShelf(item) } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(NotchTheme.textTertiary)
                }
                .buttonStyle(.plain)
                .help("Hide from shelf")
            }

            Group {
                if let img = thumbnail {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Color.white.opacity(0.08)
                }
            }
            .frame(height: 104)
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .onDrag {
                NSItemProvider(contentsOf: item.url) ?? NSItemProvider()
            }

            Text(dimsText)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.84))

            HStack(spacing: 8) {
                Text(item.url.deletingPathExtension().lastPathComponent)
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .lineLimit(1)

                Spacer()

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
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(0.75))
        }
        .padding(12)
        .frame(width: 196, height: 210, alignment: .topLeading)
        .background(
            NotchTheme.cardFill(for: appearance, hovered: isHovering),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isHovering ? Color.white.opacity(0.24) : Color.white.opacity(0.09),
                    lineWidth: 0.75
                )
        }
        .scaleEffect(isHovering ? 1.015 : 1.0)
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .onHover { isHovering = $0 }
        .task(id: item.id) {
            if let cached = ScreenshotThumbnailCache.shared.cached(for: item.url.path) {
                thumbnail = cached.0
                dimsText = cached.1
                return
            }
            let url = item.url
            if let loaded = await Task.detached(priority: .utility, operation: {
                ScreenshotThumbnailCache.shared.load(url: url)
            }).value {
                thumbnail = loaded.0
                dimsText = loaded.1
            }
        }
    }
}
