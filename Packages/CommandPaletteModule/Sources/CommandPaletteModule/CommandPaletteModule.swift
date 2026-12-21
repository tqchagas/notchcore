import AppKit
import Foundation
import NotchCoreKit
import SwiftUI

public struct QuicklinkItem: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public var alias: String
    public var name: String
    public var urlTemplate: String
    public var iconSystemName: String

    public init(
        id: String = UUID().uuidString,
        alias: String,
        name: String,
        urlTemplate: String,
        iconSystemName: String = "globe"
    ) {
        self.id = id
        self.alias = alias
        self.name = name
        self.urlTemplate = urlTemplate
        self.iconSystemName = iconSystemName
    }

    public func resolvedURL(query: String?) -> URL? {
        let trimmedQuery = query?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if urlTemplate.contains("{query}") {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&=+?#")
            let encoded = trimmedQuery.addingPercentEncoding(withAllowedCharacters: allowed) ?? trimmedQuery
            return URL(string: urlTemplate.replacingOccurrences(of: "{query}", with: encoded))
        }
        return URL(string: urlTemplate)
    }
}

public struct PaletteAction: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let iconSystemName: String
    public let accentColorName: String
    public let run: @MainActor @Sendable () -> Void

    public init(
        id: String,
        title: String,
        subtitle: String,
        iconSystemName: String,
        accentColorName: String = "accent",
        run: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.iconSystemName = iconSystemName
        self.accentColorName = accentColorName
        self.run = run
    }
}

public struct InstalledAppItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let url: URL

    public init(name: String, url: URL) {
        self.id = url.path
        self.name = name
        self.url = url
    }
}

public struct PaletteClipboardHit: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let iconSystemName: String
    public let isPinned: Bool
    public let copy: @MainActor @Sendable () -> Void

    public init(
        id: String,
        title: String,
        subtitle: String,
        iconSystemName: String = "doc.on.clipboard",
        isPinned: Bool = false,
        copy: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.iconSystemName = iconSystemName
        self.isPinned = isPinned
        self.copy = copy
    }
}

public struct PaletteScreenshotHit: Identifiable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String
    public let copy: @MainActor @Sendable () -> Void
    public let pin: @MainActor @Sendable () -> Void
    public let revealInFinder: @MainActor @Sendable () -> Void

    public init(
        id: String,
        title: String,
        subtitle: String,
        copy: @escaping @MainActor @Sendable () -> Void,
        pin: @escaping @MainActor @Sendable () -> Void,
        revealInFinder: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.copy = copy
        self.pin = pin
        self.revealInFinder = revealInFinder
    }
}

public struct PaletteProcessHit: Identifiable, Sendable {
    public let id: Int32
    public let name: String
    public let detail: String
    public let kill: @MainActor @Sendable () -> Void
    public let forceKill: @MainActor @Sendable () -> Void

    public init(
        id: Int32,
        name: String,
        detail: String,
        kill: @escaping @MainActor @Sendable () -> Void,
        forceKill: @escaping @MainActor @Sendable () -> Void
    ) {
        self.id = id
        self.name = name
        self.detail = detail
        self.kill = kill
        self.forceKill = forceKill
    }
}

@MainActor
@Observable
public final class CommandPaletteModule: NotchTabProvider, ToastProvider, SettingsSectionProvider {
    public let id = "command-palette"
    public let displayName = "Command Palette"
    public let iconSystemName = "magnifyingglass"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let tabID = "palette"
    public let tabTitle = "Search"
    public let tabIcon = "magnifyingglass"
    public let defaultTabOrder = 15
    public let requiresKeyFocus = true
    public let settingsOrder = 12

    public var query: String = ""
    public private(set) var quicklinks: [QuicklinkItem] = []
    public private(set) var mathHistory: [MathEvaluation] = []
    public private(set) var installedApps: [InstalledAppItem] = []
    public var actionsProvider: (() -> [PaletteAction])?
    public var clipboardSearchProvider: ((String) -> [(title: String, copy: () -> Void)])?
    public var clipboardItemsProvider: ((String, Int) -> [PaletteClipboardHit])?
    public var screenshotActionsProvider: (() -> [PaletteAction])?
    public var screenshotItemsProvider: ((String, Int) -> [PaletteScreenshotHit])?
    public var processSearchProvider: ((String) -> [PaletteProcessHit])?
    public var onEnterKillMode: (() -> Void)?
    public var onEnterScreenshotMode: (() -> Void)?
    public var onOpenClipboardTab: (() -> Void)?
    public var onOpenScreenshotTab: (() -> Void)?
    public var onRequestCollapse: (() -> Void)?
    public var onCollapseAndRestoreApp: (() -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let quicklinksKey = "notchcore.palette.quicklinks"
    @ObservationIgnored private var toastContinuation: AsyncStream<NotchToast>.Continuation?
    @ObservationIgnored public let toastStream: AsyncStream<NotchToast>

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let t = AsyncStream.makeStream(of: NotchToast.self)
        self.toastStream = t.stream
        self.toastContinuation = t.continuation
        loadQuicklinks()
    }

    public func start() async {
        guard state != .running else { return }
        state = .running
        let scanned = await Task.detached(priority: .utility) {
            Self.scanInstalledAppsOffMain()
        }.value
        installedApps = scanned
    }

    public func stop() async {
        state = .stopped
    }

    public func addQuicklink(alias: String, name: String, urlTemplate: String) {
        let cleanAlias = alias.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var cleanURL = urlTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanAlias.isEmpty, !cleanName.isEmpty, !cleanURL.isEmpty else { return }
        if !cleanURL.contains("://") {
            cleanURL = "https://" + cleanURL
        }
        quicklinks.insert(QuicklinkItem(alias: cleanAlias, name: cleanName, urlTemplate: cleanURL), at: 0)
        saveQuicklinks()
    }

    public func removeQuicklink(id: String) {
        quicklinks.removeAll { $0.id == id }
        saveQuicklinks()
    }

    public func copyMathResult(_ eval: MathEvaluation) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(eval.formatted, forType: .string)
        mathHistory.removeAll { $0.expression == eval.expression }
        mathHistory.insert(eval, at: 0)
        if mathHistory.count > 12 {
            mathHistory.removeLast(mathHistory.count - 12)
        }
        toastContinuation?.yield(NotchToast(
            title: "Copied \(eval.formatted)",
            subtitle: eval.expression,
            iconSystemName: "equal.circle.fill",
            accentColorName: "green",
            targetTabID: tabID,
            duration: 2.0
        ))
    }

    public func openQuicklink(_ item: QuicklinkItem, queryArg: String? = nil) {
        guard let url = item.resolvedURL(query: queryArg) else { return }
        NSWorkspace.shared.open(url)
        query = ""
        onRequestCollapse?()
    }

    public func openApp(_ app: InstalledAppItem) {
        NSWorkspace.shared.openApplication(at: app.url, configuration: NSWorkspace.OpenConfiguration())
        query = ""
        onRequestCollapse?()
    }

    /// Detects Raycast-style clipboard prefixes (`cli`, `clip`, `clipboard`, `cb`) and returns the optional filter query.
    nonisolated public static func parseClipboardQuery(_ rawQuery: String) -> String? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let head = parts.first?.lowercased() else { return nil }
        let isClipPrefix = head == "cb" || (head.count >= 3 && "clipboard".hasPrefix(head))
        guard isClipPrefix else { return nil }
        return parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
    }

    /// Detects Raycast-style screenshot prefixes (`screenshot`, `shot`, `ss`, `capture`, `captura`, `print`, and common typos)
    /// and returns the optional filter query (e.g. `window`, `full`, `area`, or a capture filename).
    nonisolated public static func parseScreenshotQuery(_ rawQuery: String) -> String? {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let head = parts.first?.lowercased() else { return nil }

        let exactAliases: Set<String> = [
            "ss", "shot", "shots", "print", "printscreen",
            "sceenshot", "scheenshot", "screnshot", "screenshoot", "screeshot"
        ]
        let isScreenshotPrefix = exactAliases.contains(head)
            || (head.count >= 4 && "screenshots".hasPrefix(head))
            || (head.count >= 4 && "captures".hasPrefix(head))
            || (head.count >= 4 && "capturas".hasPrefix(head))
            || (head.count >= 5 && "sceenshot".hasPrefix(head))
            || (head.count >= 5 && "scheenshot".hasPrefix(head))

        guard isScreenshotPrefix else { return nil }
        return parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
    }

    public func resolvedScreenshotActions(filter: String) -> [PaletteAction] {
        let all = screenshotActionsProvider?() ?? []
        let trimmed = filter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return all }
        return all.filter {
            $0.title.lowercased().contains(trimmed) || $0.subtitle.lowercased().contains(trimmed)
        }
    }

    public func resolvedScreenshotHits(filter: String, limit: Int) -> [PaletteScreenshotHit] {
        screenshotItemsProvider?(filter, limit) ?? []
    }

    public func copyScreenshotHit(_ hit: PaletteScreenshotHit) {
        hit.copy()
        query = ""
        if let onCollapseAndRestoreApp {
            onCollapseAndRestoreApp()
        } else {
            onRequestCollapse?()
        }
    }

    public func copyClipboardHit(_ hit: PaletteClipboardHit) {
        hit.copy()
        query = ""
        toastContinuation?.yield(NotchToast(
            title: "Copied from Clipboard",
            subtitle: hit.title,
            iconSystemName: "doc.on.doc.fill",
            accentColorName: "purple",
            targetTabID: "clipboard",
            duration: 1.8
        ))
        if let onCollapseAndRestoreApp {
            onCollapseAndRestoreApp()
        } else {
            onRequestCollapse?()
        }
    }

    public func resolvedClipboardHits(filter: String, limit: Int) -> [PaletteClipboardHit] {
        if let provider = clipboardItemsProvider {
            return provider(filter, limit)
        }
        guard !filter.isEmpty, let legacy = clipboardSearchProvider else { return [] }
        return legacy(filter).prefix(limit).enumerated().map { idx, item in
            PaletteClipboardHit(
                id: "legacy-\(idx)",
                title: item.title,
                subtitle: "Clipboard History",
                copy: { item.copy() }
            )
        }
    }

    public func matchQuicklinks(for rawQuery: String) -> [(item: QuicklinkItem, arg: String?)] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return quicklinks.prefix(6).map { ($0, nil) }
        }
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        let head = parts.first?.lowercased() ?? ""
        let rest = parts.count > 1 ? parts[1] : nil

        // Exact alias match with argument (e.g. "g swift concurrency" or "gh swiftterm")
        if let exact = quicklinks.first(where: { $0.alias.lowercased() == head }) {
            return [(exact, rest)]
        }

        let lower = trimmed.lowercased()
        return quicklinks.filter {
            $0.alias.lowercased().contains(lower) || $0.name.lowercased().contains(lower)
        }.map { ($0, nil) }
    }

    public func matchApps(for rawQuery: String) -> [InstalledAppItem] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return [] }
        return installedApps
            .filter { $0.name.lowercased().contains(trimmed) }
            .prefix(5)
            .map { $0 }
    }

    public func matchActions(for rawQuery: String) -> [PaletteAction] {
        let all = actionsProvider?() ?? []
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty {
            return Array(all.prefix(6))
        }
        return all.filter {
            $0.title.lowercased().contains(trimmed) || $0.subtitle.lowercased().contains(trimmed)
        }
    }

    private nonisolated static func scanInstalledAppsOffMain() -> [InstalledAppItem] {
        let dirs = [
            URL(fileURLWithPath: "/Applications"),
            URL(fileURLWithPath: "/System/Applications"),
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        ]
        var found: [InstalledAppItem] = []
        var seen = Set<String>()
        for dir in dirs {
            guard let contents = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { continue }
            for url in contents where url.pathExtension == "app" {
                let name = url.deletingPathExtension().lastPathComponent
                if seen.insert(name.lowercased()).inserted {
                    found.append(InstalledAppItem(name: name, url: url))
                }
            }
        }
        return found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func loadQuicklinks() {
        if let data = defaults.data(forKey: quicklinksKey),
           let decoded = try? JSONDecoder().decode([QuicklinkItem].self, from: data),
           !decoded.isEmpty {
            quicklinks = decoded
            return
        }
        quicklinks = [
            QuicklinkItem(alias: "g", name: "Google Search", urlTemplate: "https://www.google.com/search?q={query}", iconSystemName: "magnifyingglass"),
            QuicklinkItem(alias: "gh", name: "GitHub", urlTemplate: "https://github.com/search?q={query}", iconSystemName: "chevron.left.forwardslash.chevron.right"),
            QuicklinkItem(alias: "yt", name: "YouTube", urlTemplate: "https://www.youtube.com/results?search_query={query}", iconSystemName: "play.rectangle.fill"),
            QuicklinkItem(alias: "gpt", name: "ChatGPT", urlTemplate: "https://chatgpt.com/", iconSystemName: "bubble.left.and.bubble.right.fill"),
            QuicklinkItem(alias: "claude", name: "Claude", urlTemplate: "https://claude.ai/", iconSystemName: "sparkles"),
            QuicklinkItem(alias: "fig", name: "Figma", urlTemplate: "https://www.figma.com/", iconSystemName: "paintbrush.pointed.fill"),
            QuicklinkItem(alias: "mail", name: "Gmail", urlTemplate: "https://mail.google.com/", iconSystemName: "envelope.fill"),
            QuicklinkItem(alias: "cal", name: "Google Calendar", urlTemplate: "https://calendar.google.com/", iconSystemName: "calendar")
        ]
    }

    private func saveQuicklinks() {
        if let data = try? JSONEncoder().encode(quicklinks) {
            defaults.set(data, forKey: quicklinksKey)
        }
    }

    public func makeTabView() -> AnyView {
        AnyView(CommandPaletteTabView(module: self))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(QuicklinksSettingsView(module: self))
    }
}

private struct CommandPaletteTabView: View {
    @Bindable var module: CommandPaletteModule
    @FocusState private var searchFocused: Bool
    @State private var selectedIndex: Int = 0

    private struct SelectableEntry: Identifiable {
        let id: String
        let run: @MainActor () -> Void
    }

    var body: some View {
        let mathResult = QuickMathEngine.evaluate(module.query)
        let trimmedQuery = module.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isKillCommand = trimmedQuery.lowercased() == "kill" || trimmedQuery.lowercased().hasPrefix("kill ")
        let killArg = isKillCommand ? String(trimmedQuery.dropFirst(4)).trimmingCharacters(in: .whitespaces) : nil
        let clipboardModeFilter = isKillCommand ? nil : CommandPaletteModule.parseClipboardQuery(trimmedQuery)
        let isClipboardMode = clipboardModeFilter != nil
        let screenshotModeFilter = (isKillCommand || isClipboardMode) ? nil : CommandPaletteModule.parseScreenshotQuery(trimmedQuery)
        let isScreenshotMode = screenshotModeFilter != nil

        let processHits = isKillCommand ? (module.processSearchProvider?(killArg ?? "") ?? []) : []
        let screenshotActions = isScreenshotMode ? module.resolvedScreenshotActions(filter: screenshotModeFilter ?? "") : []
        let screenshotHits = isScreenshotMode ? module.resolvedScreenshotHits(filter: screenshotModeFilter ?? "", limit: 8) : []
        let clipboardHits: [PaletteClipboardHit] = {
            if let clipFilter = clipboardModeFilter {
                return module.resolvedClipboardHits(filter: clipFilter, limit: 12)
            }
            if !isKillCommand && !isScreenshotMode && trimmedQuery.count >= 2 {
                return module.resolvedClipboardHits(filter: trimmedQuery, limit: 4)
            }
            return []
        }()
        let matchedLinks = (isKillCommand || isClipboardMode || isScreenshotMode) ? [] : module.matchQuicklinks(for: module.query)
        let matchedApps = (isKillCommand || isClipboardMode || isScreenshotMode) ? [] : module.matchApps(for: module.query)
        let matchedActions = (isKillCommand || isClipboardMode || isScreenshotMode) ? [] : module.matchActions(for: module.query)

        // Build ordered selectable rows matching visual order for ↑ / ↓ / ↩ keyboard navigation (Raycast UX).
        var orderedEntries: [SelectableEntry] = []
        if isClipboardMode {
            for hit in clipboardHits {
                orderedEntries.append(SelectableEntry(id: "clip-\(hit.id)") {
                    module.copyClipboardHit(hit)
                })
            }
        } else if isScreenshotMode {
            for action in screenshotActions {
                orderedEntries.append(SelectableEntry(id: "shot-act-\(action.id)") {
                    action.run()
                    module.query = ""
                })
            }
            for hit in screenshotHits {
                orderedEntries.append(SelectableEntry(id: "shot-hit-\(hit.id)") {
                    module.copyScreenshotHit(hit)
                })
            }
        } else {
            if let killArg, !killArg.isEmpty {
                for proc in processHits {
                    orderedEntries.append(SelectableEntry(id: "proc-\(proc.id)") {
                        proc.kill()
                        module.query = ""
                    })
                }
            }
            if let eval = mathResult {
                orderedEntries.append(SelectableEntry(id: "math-eval") {
                    module.copyMathResult(eval)
                })
            }
            for pair in matchedLinks {
                orderedEntries.append(SelectableEntry(id: "link-\(pair.item.id)") {
                    module.openQuicklink(pair.item, queryArg: pair.arg)
                })
            }
            for app in matchedApps {
                orderedEntries.append(SelectableEntry(id: "app-\(app.id)") {
                    module.openApp(app)
                })
            }
            for hit in clipboardHits {
                orderedEntries.append(SelectableEntry(id: "clip-\(hit.id)") {
                    module.copyClipboardHit(hit)
                })
            }
            for action in matchedActions {
                orderedEntries.append(SelectableEntry(id: "act-\(action.id)") {
                    action.run()
                    module.query = ""
                })
            }
        }

        let clampedSelection = orderedEntries.isEmpty ? -1 : min(max(0, selectedIndex), orderedEntries.count - 1)
        let selectedRowID: String? = clampedSelection >= 0 ? orderedEntries[clampedSelection].id : nil

        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: isClipboardMode ? "doc.on.clipboard.fill" : (isScreenshotMode ? "camera.viewfinder" : "magnifyingglass"))
                    .foregroundStyle(isClipboardMode ? NotchTheme.purple : (isScreenshotMode ? NotchTheme.cyan : .white.opacity(0.6)))
                TextField("Type screenshot, clipboard, calc (15% de 890), kill <app>, quicklinks, apps…", text: $module.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused($searchFocused)
                    .onKeyPress(.downArrow) {
                        guard !orderedEntries.isEmpty else { return .ignored }
                        selectedIndex = (clampedSelection + 1) % orderedEntries.count
                        return .handled
                    }
                    .onKeyPress(.upArrow) {
                        guard !orderedEntries.isEmpty else { return .ignored }
                        selectedIndex = (clampedSelection - 1 + orderedEntries.count) % orderedEntries.count
                        return .handled
                    }
                    .onSubmit {
                        if clampedSelection >= 0, clampedSelection < orderedEntries.count {
                            orderedEntries[clampedSelection].run()
                        } else if isClipboardMode {
                            module.onOpenClipboardTab?()
                            module.query = ""
                        } else if isScreenshotMode {
                            module.onOpenScreenshotTab?()
                            module.query = ""
                        }
                    }

                if !module.query.isEmpty {
                    Button {
                        module.query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.white.opacity(0.5))
                    }
                    .buttonStyle(.plain)
                }

                Text("↑↓ ↩")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.45))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 5))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .padding(.horizontal, 14)
            .padding(.top, 8)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if isClipboardMode {
                            HStack {
                                sectionHeader(
                                    (clipboardModeFilter?.isEmpty == false)
                                        ? "Clipboard History — \"\(clipboardModeFilter!)\" (↩ Copy)"
                                        : "Clipboard History (↑↓ Select • ↩ Copy)"
                                )
                                Spacer()
                                if let openFull = module.onOpenClipboardTab {
                                    Button("Full View (⌃⌥V)") {
                                        module.query = ""
                                        openFull()
                                    }
                                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.purple))
                                }
                            }

                            if clipboardHits.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "doc.on.clipboard")
                                        .foregroundStyle(NotchTheme.textTertiary)
                                    Text(clipboardModeFilter?.isEmpty == false ? "No clipboard items matching \"\(clipboardModeFilter!)\"" : "Clipboard history is empty.")
                                        .font(.system(size: 12))
                                        .foregroundStyle(NotchTheme.textSecondary)
                                }
                                .padding(.vertical, 10)
                            } else {
                                ForEach(clipboardHits) { hit in
                                    let rowID = "clip-\(hit.id)"
                                    paletteRow(
                                        icon: hit.isPinned ? "star.fill" : hit.iconSystemName,
                                        tint: hit.isPinned ? NotchTheme.amber : NotchTheme.purple,
                                        title: hit.title,
                                        subtitle: hit.subtitle,
                                        badge: "Copy ↩",
                                        isSelected: selectedRowID == rowID
                                    ) {
                                        module.copyClipboardHit(hit)
                                    }
                                    .id(rowID)
                                }
                            }
                        }

                        if isScreenshotMode {
                            HStack {
                                sectionHeader(
                                    (screenshotModeFilter?.isEmpty == false)
                                        ? "Screenshot Options — \"\(screenshotModeFilter!)\" (↩ Run)"
                                        : "Screenshot Options (↑↓ Select • ↩ Run)"
                                )
                                Spacer()
                                if let openShelf = module.onOpenScreenshotTab {
                                    Button("Captures Shelf") {
                                        module.query = ""
                                        openShelf()
                                    }
                                    .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.cyan))
                                }
                            }

                            if screenshotActions.isEmpty && screenshotHits.isEmpty {
                                HStack(spacing: 8) {
                                    Image(systemName: "camera.viewfinder")
                                        .foregroundStyle(NotchTheme.textTertiary)
                                    Text("No screenshot options or captures matching \"\(screenshotModeFilter ?? "")\"")
                                        .font(.system(size: 12))
                                        .foregroundStyle(NotchTheme.textSecondary)
                                }
                                .padding(.vertical, 10)
                            } else {
                                ForEach(screenshotActions) { action in
                                    let rowID = "shot-act-\(action.id)"
                                    paletteRow(
                                        icon: action.iconSystemName,
                                        tint: NotchTheme.cyan,
                                        title: action.title,
                                        subtitle: action.subtitle,
                                        badge: "Run ↩",
                                        isSelected: selectedRowID == rowID
                                    ) {
                                        action.run()
                                        module.query = ""
                                    }
                                    .id(rowID)
                                }

                                if !screenshotHits.isEmpty {
                                    sectionHeader("Recent Captures (↩ Copy • Pin • Finder)")
                                    ForEach(screenshotHits) { hit in
                                        let rowID = "shot-hit-\(hit.id)"
                                        let isSel = selectedRowID == rowID
                                        HStack(spacing: 10) {
                                            Button {
                                                module.copyScreenshotHit(hit)
                                            } label: {
                                                HStack(spacing: 10) {
                                                    Image(systemName: "photo.fill")
                                                        .font(.system(size: 12, weight: .semibold))
                                                        .foregroundStyle(NotchTheme.cyan)
                                                        .frame(width: 28, height: 28)
                                                        .background(NotchTheme.cyan.opacity(isSel ? 0.28 : 0.18), in: RoundedRectangle(cornerRadius: 8))

                                                    VStack(alignment: .leading, spacing: 1) {
                                                        Text(hit.title)
                                                            .font(.system(size: 12, weight: isSel ? .semibold : .medium))
                                                            .foregroundStyle(.white)
                                                            .lineLimit(1)
                                                        Text(hit.subtitle)
                                                            .font(.system(size: 10.5))
                                                            .foregroundStyle(.white.opacity(0.55))
                                                            .lineLimit(1)
                                                    }
                                                    Spacer()
                                                }
                                            }
                                            .buttonStyle(.plain)

                                            Button {
                                                hit.pin()
                                                module.query = ""
                                            } label: {
                                                Image(systemName: "pin")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.white.opacity(0.8))
                                                    .padding(5)
                                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                                            }
                                            .buttonStyle(.plain)
                                            .help("Pin floating window")

                                            Button {
                                                hit.revealInFinder()
                                                module.query = ""
                                            } label: {
                                                Image(systemName: "folder")
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(.white.opacity(0.8))
                                                    .padding(5)
                                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                                            }
                                            .buttonStyle(.plain)
                                            .help("Reveal in Finder")

                                            Text("Copy ↩")
                                                .font(.system(size: 10, weight: .semibold))
                                                .foregroundStyle(isSel ? .white : .white.opacity(0.65))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 3)
                                                .background(
                                                    isSel ? NotchTheme.cyan.opacity(0.35) : Color.white.opacity(0.08),
                                                    in: Capsule()
                                                )
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 7)
                                        .background(
                                            isSel ? Color.white.opacity(0.16) : Color(red: 0.145, green: 0.145, blue: 0.155),
                                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        )
                                        .overlay {
                                            if isSel {
                                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                    .strokeBorder(NotchTheme.cyan.opacity(0.55), lineWidth: 1)
                                            }
                                        }
                                        .id(rowID)
                                    }
                                }
                            }
                        }

                        if !processHits.isEmpty {
                            sectionHeader(
                                (killArg?.isEmpty == false)
                                    ? "Kill Process (↩ Kill • ⚡ Force Kill)"
                                    : "Kill Process — type process name to filter"
                            )
                            ForEach(processHits) { proc in
                                let rowID = "proc-\(proc.id)"
                                let isSel = selectedRowID == rowID
                                HStack(spacing: 10) {
                                    Image(systemName: "xmark.octagon.fill")
                                        .font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(.red)
                                        .frame(width: 28, height: 28)
                                        .background(Color.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))

                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(proc.name)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(proc.detail)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.white.opacity(0.6))
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Button("Kill") {
                                        proc.kill()
                                        module.query = ""
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.mini)

                                    Button {
                                        proc.forceKill()
                                        module.query = ""
                                    } label: {
                                        Image(systemName: "bolt.fill")
                                    }
                                    .buttonStyle(.borderedProminent)
                                    .tint(.red)
                                    .controlSize(.mini)
                                    .help("Force Kill (SIGKILL)")
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    isSel ? Color.white.opacity(0.16) : Color(red: 0.145, green: 0.145, blue: 0.155),
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                )
                                .overlay {
                                    if isSel {
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .strokeBorder(Color.red.opacity(0.55), lineWidth: 1)
                                    }
                                }
                                .id(rowID)
                            }
                        }

                        if let eval = mathResult {
                            let isSel = selectedRowID == "math-eval"
                            Button {
                                module.copyMathResult(eval)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(eval.expression)
                                            .font(.caption)
                                            .foregroundStyle(.white.opacity(0.65))
                                        Text("= \(eval.formatted)")
                                            .font(.system(size: 24, weight: .bold, design: .rounded))
                                            .foregroundStyle(.green)
                                    }
                                    Spacer()
                                    Label("Copy (↩)", systemImage: "doc.on.doc")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white.opacity(0.85))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.green.opacity(0.24), in: Capsule())
                                }
                                .padding(12)
                                .background(Color(red: 0.145, green: 0.165, blue: 0.155), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .overlay {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .strokeBorder(Color.green.opacity(isSel ? 0.75 : 0.35), lineWidth: isSel ? 1.2 : 0.75)
                                }
                            }
                            .buttonStyle(.plain)
                            .id("math-eval")
                        }

                        if !matchedLinks.isEmpty {
                            sectionHeader("Quicklinks")
                            ForEach(matchedLinks, id: \.item.id) { pair in
                                let rowID = "link-\(pair.item.id)"
                                paletteRow(
                                    icon: pair.item.iconSystemName,
                                    tint: .blue,
                                    title: pair.arg.map { "\(pair.item.name): \($0)" } ?? pair.item.name,
                                    subtitle: "\(pair.item.alias) • \(pair.item.urlTemplate)",
                                    badge: "Open ↩",
                                    isSelected: selectedRowID == rowID
                                ) {
                                    module.openQuicklink(pair.item, queryArg: pair.arg)
                                }
                                .id(rowID)
                            }
                        }

                        if !matchedApps.isEmpty {
                            sectionHeader("Applications")
                            ForEach(matchedApps) { app in
                                let rowID = "app-\(app.id)"
                                paletteRow(
                                    icon: "app.fill",
                                    tint: .purple,
                                    title: app.name,
                                    subtitle: app.url.path,
                                    badge: "Launch",
                                    isSelected: selectedRowID == rowID
                                ) {
                                    module.openApp(app)
                                }
                                .id(rowID)
                            }
                        }

                        if !isClipboardMode && !clipboardHits.isEmpty {
                            sectionHeader("Clipboard Matches")
                            ForEach(clipboardHits) { hit in
                                let rowID = "clip-\(hit.id)"
                                paletteRow(
                                    icon: hit.isPinned ? "star.fill" : hit.iconSystemName,
                                    tint: hit.isPinned ? NotchTheme.amber : NotchTheme.purple,
                                    title: hit.title,
                                    subtitle: hit.subtitle,
                                    badge: "Copy ↩",
                                    isSelected: selectedRowID == rowID
                                ) {
                                    module.copyClipboardHit(hit)
                                }
                                .id(rowID)
                            }
                        }

                        if !matchedActions.isEmpty {
                            sectionHeader("NotchCore Actions")
                            ForEach(matchedActions) { action in
                                let rowID = "act-\(action.id)"
                                paletteRow(
                                    icon: action.iconSystemName,
                                    tint: .orange,
                                    title: action.title,
                                    subtitle: action.subtitle,
                                    badge: "Run",
                                    isSelected: selectedRowID == rowID
                                ) {
                                    action.run()
                                    module.query = ""
                                }
                                .id(rowID)
                            }
                        }

                        if module.query.isEmpty && !module.mathHistory.isEmpty {
                            sectionHeader("Recent Calculations")
                            ForEach(module.mathHistory.prefix(4), id: \.expression) { item in
                                paletteRow(
                                    icon: "equal.circle",
                                    tint: .green,
                                    title: "\(item.expression) = \(item.formatted)",
                                    subtitle: "Click to copy result",
                                    badge: "Copy",
                                    isSelected: false
                                ) {
                                    module.copyMathResult(item)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
                .onChange(of: selectedRowID) { _, newID in
                    if let newID {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(newID, anchor: .center)
                        }
                    }
                }
            }
        }
        .onKeyPress(.downArrow) {
            guard !orderedEntries.isEmpty else { return .ignored }
            selectedIndex = (clampedSelection + 1) % orderedEntries.count
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard !orderedEntries.isEmpty else { return .ignored }
            selectedIndex = (clampedSelection - 1 + orderedEntries.count) % orderedEntries.count
            return .handled
        }
        .onChange(of: module.query) { _, _ in
            selectedIndex = 0
        }
        .onAppear {
            selectedIndex = 0
            searchFocused = true
            DispatchQueue.main.async {
                searchFocused = true
            }
        }
        .onChange(of: isKillCommand) { _, enteredKill in
            if enteredKill {
                module.onEnterKillMode?()
            }
        }
        .onChange(of: isScreenshotMode) { _, enteredScreenshot in
            if enteredScreenshot {
                module.onEnterScreenshotMode?()
            }
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white.opacity(0.45))
            .padding(.top, 2)
    }

    private func paletteRow(
        icon: String,
        tint: Color,
        title: String,
        subtitle: String,
        badge: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(tint.opacity(isSelected ? 0.28 : 0.18), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(isSelected ? 0.72 : 0.55))
                        .lineLimit(1)
                }

                Spacer()

                Text(badge)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isSelected ? .white : .white.opacity(0.6))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(isSelected ? tint.opacity(0.35) : Color.white.opacity(0.08), in: Capsule())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                isSelected ? Color.white.opacity(0.15) : Color(red: 0.145, green: 0.145, blue: 0.155),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(tint.opacity(0.55), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct QuicklinksSettingsView: View {
    @Bindable var module: CommandPaletteModule
    @State private var alias = ""
    @State private var name = ""
    @State private var urlTemplate = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Command Palette & Quicklinks (⌃⌥K)")
                .font(.headline)
                .foregroundStyle(.white)

            HStack(spacing: 6) {
                TextField("Alias (e.g. docs)", text: $alias)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                TextField("Name", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 120)
                TextField("URL (use {query} for search)", text: $urlTemplate)
                    .textFieldStyle(.roundedBorder)
                Button("Add") {
                    module.addQuicklink(alias: alias, name: name, urlTemplate: urlTemplate)
                    alias = ""
                    name = ""
                    urlTemplate = ""
                }
                .controlSize(.small)
                .disabled(alias.isEmpty || name.isEmpty || urlTemplate.isEmpty)
            }

            ForEach(module.quicklinks) { link in
                HStack {
                    Text(link.alias)
                        .font(.caption.monospaced().weight(.bold))
                        .foregroundStyle(.blue)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.blue.opacity(0.18), in: Capsule())
                    Text(link.name)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                    Text(link.urlTemplate)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                    Spacer()
                    Button {
                        module.removeQuicklink(id: link.id)
                    } label: {
                        Image(systemName: "trash")
                            .font(.caption)
                            .foregroundStyle(.red.opacity(0.8))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
