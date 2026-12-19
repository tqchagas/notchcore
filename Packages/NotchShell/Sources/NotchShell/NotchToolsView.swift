import AppKit
import NotchCoreKit
import SwiftUI

enum NotchToolCategory: String, CaseIterable, Identifiable {
    case all = "All"
    case capture = "Capture"
    case focus = "Focus"
    case dev = "Dev"
    case system = "System"

    var id: String { rawValue }
}

private struct NotchToolTile: Identifiable {
    let id: String
    let title: String
    let icon: String
    let category: NotchToolCategory
    let shortcut: String?
    let isActive: Bool
    let accent: Color
    let action: @MainActor () -> Void
}

/// NotchClippy-inspired categorized Tools Hub (search + left category sidebar + shortcut-badged tile grid).
struct NotchToolsView: View {
    @Environment(\.notchAppearance) private var appearance
    @Environment(\.notchAccent) private var accentPreset

    let registry: ModuleRegistry
    let onSelectTab: @MainActor (String) -> Void
    let onToggleLook: @MainActor () -> Void

    @State private var searchText = ""
    @State private var selectedCategory: NotchToolCategory = .all

    private var allTools: [NotchToolTile] {
        var tiles: [NotchToolTile] = []
        let enabledTabIDs = Set(registry.tabs.map(\.tabID))

        if enabledTabIDs.contains("palette") {
            tiles.append(NotchToolTile(
                id: "tool-palette",
                title: "Command",
                icon: "magnifyingglass",
                category: .dev,
                shortcut: "⌃⌥K",
                isActive: false,
                accent: NotchTheme.accent(for: accentPreset)
            ) {
                onSelectTab("palette")
            })
        }

        if !registry.tabSections(for: .ai).isEmpty {
            tiles.append(NotchToolTile(
                id: "tool-agents",
                title: "Agents & AI",
                icon: "sparkles",
                category: .dev,
                shortcut: "⌘2",
                isActive: registry.tabNeedsAttention("ai"),
                accent: NotchTheme.purple
            ) {
                onSelectTab("ai")
            })
        }

        if enabledTabIDs.contains("shelf") {
            tiles.append(NotchToolTile(
                id: "tool-screenshot",
                title: "Captures",
                icon: "viewfinder",
                category: .capture,
                shortcut: "⌘7",
                isActive: false,
                accent: NotchTheme.blue
            ) {
                onSelectTab("shelf")
            })
        }

        if enabledTabIDs.contains("mirror") {
            tiles.append(NotchToolTile(
                id: "tool-mirror",
                title: "Mirror",
                icon: "video",
                category: .capture,
                shortcut: nil,
                isActive: false,
                accent: NotchTheme.cyan
            ) {
                onSelectTab("mirror")
            })
        }

        if enabledTabIDs.contains("clipboard") {
            tiles.append(NotchToolTile(
                id: "tool-clipboard",
                title: "Clipboard",
                icon: "doc.on.clipboard",
                category: .capture,
                shortcut: "⌃⌥V",
                isActive: false,
                accent: NotchTheme.purple
            ) {
                onSelectTab("clipboard")
            })
        }

        if enabledTabIDs.contains("terminal") {
            tiles.append(NotchToolTile(
                id: "tool-terminal",
                title: "Terminal",
                icon: "terminal",
                category: .dev,
                shortcut: "⌘5",
                isActive: false,
                accent: NotchTheme.cyan
            ) {
                onSelectTab("terminal")
            })
        }

        if enabledTabIDs.contains("processes") {
            tiles.append(NotchToolTile(
                id: "tool-kill",
                title: "Kill Process",
                icon: "xmark.octagon",
                category: .dev,
                shortcut: "⌘6",
                isActive: false,
                accent: NotchTheme.red
            ) {
                onSelectTab("processes")
            })
        }

        if registry.settings.isModuleEnabled("pomodoro", defaultValue: true) {
            tiles.append(NotchToolTile(
                id: "tool-timer",
                title: "Focus Timer",
                icon: "timer",
                category: .focus,
                shortcut: "⌘1",
                isActive: false,
                accent: NotchTheme.mint
            ) {
                onSelectTab("home")
            })
        }

        // Include live header quick toggles (Keep Awake, Clean Lock, etc.) directly as interactive tiles
        for quick in registry.headerQuickActions {
            let category: NotchToolCategory = quick.id.contains("awake") ? .focus : .system
            let shortName = quick.id.contains("awake") ? "Awake" : (quick.id.contains("clean") ? "Clean Lock" : quick.helpText)
            tiles.append(NotchToolTile(
                id: "tool-\(quick.id)",
                title: shortName,
                icon: quick.iconSystemName,
                category: category,
                shortcut: nil,
                isActive: quick.isActive,
                accent: NotchTheme.accent(named: quick.activeAccentName),
                action: quick.action
            ))
        }

        tiles.append(NotchToolTile(
            id: "tool-look",
            title: appearance == .black ? "Liquid Glass" : "Black Look",
            icon: appearance == .black ? "sparkles.rectangle.stack" : "moon.fill",
            category: .system,
            shortcut: nil,
            isActive: appearance == .liquidGlass,
            accent: NotchTheme.accent(for: accentPreset)
        ) {
            onToggleLook()
        })

        tiles.append(NotchToolTile(
            id: "tool-settings",
            title: "Settings",
            icon: "gearshape",
            category: .system,
            shortcut: nil,
            isActive: false,
            accent: .white
        ) {
            onSelectTab("settings")
        })

        return tiles
    }

    private var filteredTools: [NotchToolTile] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return allTools.filter { tile in
            let catMatch = (selectedCategory == .all || tile.category == selectedCategory)
            let textMatch = q.isEmpty || tile.title.lowercased().contains(q) || tile.category.rawValue.lowercased().contains(q)
            return catMatch && textMatch
        }
    }

    private func count(for cat: NotchToolCategory) -> Int {
        if cat == .all { return allTools.count }
        return allTools.filter { $0.category == cat }.count
    }

    var body: some View {
        VStack(spacing: 10) {
            // Search strip
            HStack(spacing: 10) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11.5))
                        .foregroundStyle(NotchTheme.textSecondary)
                    TextField("Search tools", text: $searchText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(NotchTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .frame(width: 240)
                .background(Color.white.opacity(0.08), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.6)
                }

                Spacer()

                Text("\(filteredTools.count)")
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                    .foregroundStyle(NotchTheme.textSecondary)
            }
            .padding(.horizontal, 14)

            HStack(alignment: .top, spacing: 12) {
                // LEFT CATEGORY SIDEBAR (NotchClippy Image 1)
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(NotchToolCategory.allCases) { cat in
                        let isSelected = selectedCategory == cat
                        Button {
                            withAnimation(NotchTheme.snappySpring) {
                                selectedCategory = cat
                            }
                        } label: {
                            HStack {
                                Text(cat.rawValue)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .white : NotchTheme.textSecondary)
                                Spacer()
                                Text("\(count(for: cat))")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(isSelected ? .white.opacity(0.75) : NotchTheme.textTertiary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                            .background(
                                isSelected ? Color.white.opacity(0.12) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                }
                .frame(width: 112)

                // RIGHT TOOL TILE GRID (NotchClippy Image 1)
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVGrid(
                        columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 5),
                        spacing: 10
                    ) {
                        ForEach(filteredTools) { tile in
                            ToolGridTileButton(tile: tile)
                        }
                    }
                    .padding(.bottom, 10)
                }
            }
            .padding(.horizontal, 14)
        }
    }
}

private struct ToolGridTileButton: View {
    @Environment(\.notchAppearance) private var appearance
    let tile: NotchToolTile
    @State private var isHovering = false

    var body: some View {
        Button(action: tile.action) {
            ZStack(alignment: .topTrailing) {
                VStack(spacing: 9) {
                    Image(systemName: tile.icon)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(tile.isActive ? tile.accent : .white.opacity(isHovering ? 1.0 : 0.88))
                    Text(tile.title)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(isHovering ? 0.96 : 0.78))
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 88)

                if let shortcut = tile.shortcut {
                    Text(shortcut)
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(NotchTheme.textTertiary)
                        .padding(.top, 7)
                        .padding(.trailing, 8)
                } else if tile.isActive {
                    Circle()
                        .fill(tile.accent)
                        .frame(width: 6, height: 6)
                        .padding(.top, 9)
                        .padding(.trailing, 9)
                }
            }
            .background(
                tile.isActive
                    ? tile.accent.opacity(0.16)
                    : NotchTheme.cardFill(for: appearance, hovered: isHovering),
                in: RoundedRectangle(cornerRadius: 15, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(
                        tile.isActive ? tile.accent.opacity(0.42) : Color.white.opacity(isHovering ? 0.18 : 0.08),
                        lineWidth: 0.75
                    )
            }
            .scaleEffect(isHovering ? 1.02 : 1.0)
            .animation(.easeOut(duration: 0.13), value: isHovering)
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}
