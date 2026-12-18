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

                Button {
                    module.captureInteractiveScreenshot()
                } label: {
                    Label("Capture", systemImage: "plus")
                }
                .buttonStyle(NotchPillButtonStyle(tint: accent, isProminent: true))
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

private struct ScreenshotCardView: View {
    @Environment(\.notchAppearance) private var appearance
    let item: StagedScreenshot
    let module: ScreenshotShelfModule
    @State private var isHovering = false

    var body: some View {
        let img = NSImage(contentsOf: item.url)
        let dimsText: String = {
            if let img {
                return "\(Int(img.size.width)) × \(Int(img.size.height))"
            }
            return "PNG"
        }()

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
                if let img {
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
    }
}
