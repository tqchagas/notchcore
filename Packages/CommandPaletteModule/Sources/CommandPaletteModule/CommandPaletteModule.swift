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
            let encoded = trimmedQuery.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmedQuery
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
    public var processSearchProvider: ((String) -> [PaletteProcessHit])?
    public var onRequestCollapse: (() -> Void)?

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
        scanInstalledApps()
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

    private func scanInstalledApps() {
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
        installedApps = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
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

    var body: some View {
        let mathResult = QuickMathEngine.evaluate(module.query)
        let trimmedQuery = module.query.trimmingCharacters(in: .whitespacesAndNewlines)
        let isKillCommand = trimmedQuery.lowercased() == "kill" || trimmedQuery.lowercased().hasPrefix("kill ")
        let killArg = isKillCommand ? String(trimmedQuery.dropFirst(4)).trimmingCharacters(in: .whitespaces) : nil
        let processHits = isKillCommand ? (module.processSearchProvider?(killArg ?? "") ?? []) : []
        let matchedLinks = isKillCommand ? [] : module.matchQuicklinks(for: module.query)
        let matchedApps = isKillCommand ? [] : module.matchApps(for: module.query)
        let matchedActions = isKillCommand ? [] : module.matchActions(for: module.query)
        let clipboardHits = (!isKillCommand && module.query.count >= 2) ? (module.clipboardSearchProvider?(module.query) ?? []) : []

        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.white.opacity(0.6))
                TextField("Calc (15% de 890), kill <process>, Quicklinks (g, gh), Apps, Clipboard…", text: $module.query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .foregroundStyle(.white)
                    .focused($searchFocused)
                    .onSubmit {
                        if let firstProc = processHits.first {
                            firstProc.kill()
                            module.query = ""
                        } else if let mathResult {
                            module.copyMathResult(mathResult)
                        } else if let firstLink = matchedLinks.first {
                            module.openQuicklink(firstLink.item, queryArg: firstLink.arg)
                        } else if let firstApp = matchedApps.first {
                            module.openApp(firstApp)
                        } else if let firstAction = matchedActions.first {
                            firstAction.run()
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

                Text("⌃⌥K")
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

            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !processHits.isEmpty {
                        sectionHeader("Kill Process (↩ Kill • ⚡ Force Kill)")
                        ForEach(processHits) { proc in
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
                            .background(Color(red: 0.145, green: 0.145, blue: 0.155), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        }
                    }

                    if let eval = mathResult {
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
                                    .strokeBorder(Color.green.opacity(0.35), lineWidth: 0.75)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    if !matchedLinks.isEmpty {
                        sectionHeader("Quicklinks")
                        ForEach(matchedLinks, id: \.item.id) { pair in
                            paletteRow(
                                icon: pair.item.iconSystemName,
                                tint: .blue,
                                title: pair.arg.map { "\(pair.item.name): \($0)" } ?? pair.item.name,
                                subtitle: "\(pair.item.alias) • \(pair.item.urlTemplate)",
                                badge: "Open ↩"
                            ) {
                                module.openQuicklink(pair.item, queryArg: pair.arg)
                            }
                        }
                    }

                    if !matchedApps.isEmpty {
                        sectionHeader("Applications")
                        ForEach(matchedApps) { app in
                            paletteRow(
                                icon: "app.fill",
                                tint: .purple,
                                title: app.name,
                                subtitle: app.url.path,
                                badge: "Launch"
                            ) {
                                module.openApp(app)
                            }
                        }
                    }

                    if !clipboardHits.isEmpty {
                        sectionHeader("Clipboard Matches")
                        ForEach(Array(clipboardHits.prefix(4).enumerated()), id: \.offset) { _, hit in
                            paletteRow(
                                icon: "doc.on.clipboard",
                                tint: .purple,
                                title: hit.title,
                                subtitle: "Clipboard History",
                                badge: "Copy"
                            ) {
                                hit.copy()
                            }
                        }
                    }

                    if !matchedActions.isEmpty {
                        sectionHeader("NotchCore Actions")
                        ForEach(matchedActions) { action in
                            paletteRow(
                                icon: action.iconSystemName,
                                tint: .orange,
                                title: action.title,
                                subtitle: action.subtitle,
                                badge: "Run"
                            ) {
                                action.run()
                                module.query = ""
                            }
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
                                badge: "Copy"
                            ) {
                                module.copyMathResult(item)
                            }
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
        .onAppear {
            searchFocused = true
        }
    }

    private func sectionHeader(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(.white.opacity(0.45))
            .padding(.top, 2)
    }

    private func paletteRow(icon: String, tint: Color, title: String, subtitle: String, badge: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.white.opacity(0.55))
                        .lineLimit(1)
                }

                Spacer()

                Text(badge)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(red: 0.145, green: 0.145, blue: 0.155), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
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
