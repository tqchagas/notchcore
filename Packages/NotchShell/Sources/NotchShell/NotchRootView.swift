import NotchCoreKit
import SwiftUI

public struct NotchRootView: View {
    @Bindable var viewModel: NotchShellViewModel
    let onRequestExpand: (String?) -> Void
    let onRequestCollapse: () -> Void
    let onRequestPeek: (Bool) -> Void
    let onRequestRelayout: () -> Void

    @State private var hoverWorkItem: DispatchWorkItem?

    public init(
        viewModel: NotchShellViewModel,
        onRequestExpand: @escaping (String?) -> Void,
        onRequestCollapse: @escaping () -> Void,
        onRequestPeek: @escaping (Bool) -> Void,
        onRequestRelayout: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.onRequestExpand = onRequestExpand
        self.onRequestCollapse = onRequestCollapse
        self.onRequestPeek = onRequestPeek
        self.onRequestRelayout = onRequestRelayout
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: viewModel.presentation == .expanded ? 24 : 18, style: .continuous)

        VStack(spacing: 0) {
            if viewModel.presentation == .expanded {
                expandedContent
            } else {
                collapsedAndOverlayContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .adaptiveGlass(in: shape, interactive: true)
        .shadow(color: .black.opacity(0.45), radius: viewModel.presentation == .expanded ? 22 : 10, y: 6)
        .onHover { hovering in
            handleHoverChange(hovering)
        }
        .onChange(of: viewModel.registry.liveActivities.visibleActivities) { _, _ in
            onRequestRelayout()
        }
        .onChange(of: viewModel.registry.liveActivities.activeOverlay?.id) { _, _ in
            onRequestRelayout()
        }
    }

    @ViewBuilder
    private var collapsedAndOverlayContent: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                let activities = viewModel.registry.liveActivities.visibleActivities
                if activities.isEmpty {
                    idlePillContent
                } else {
                    ForEach(activities) { item in
                        liveActivitySlot(item)
                    }
                }
            }
            .frame(height: 32)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
            .onTapGesture {
                onRequestExpand(nil)
            }

            if let overlay = viewModel.registry.liveActivities.activeOverlay {
                overlay.viewFactory()
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            } else if viewModel.presentation == .peek,
                      let first = viewModel.registry.liveActivities.visibleActivities.first,
                      let peekView = viewModel.registry.peekView(for: first) {
                peekView
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
    }

    private var idlePillContent: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(Color.green.opacity(0.85))
                .frame(width: 6, height: 6)
            Text(AppBranding.displayName)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.82))
        }
    }

    private func liveActivitySlot(_ item: LiveActivityItem) -> some View {
        HStack(spacing: 5) {
            Image(systemName: item.iconSystemName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(color(for: item.accentColorName))
            Text(item.title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .lineLimit(1)
            if let subtitle = item.subtitle {
                Text(subtitle)
                    .font(.system(size: 10, weight: .regular, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    private var expandedContent: some View {
        VStack(spacing: 0) {
            topTabBar
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 8)

            Divider()
                .overlay(Color.white.opacity(0.12))

            Group {
                switch viewModel.selectedTabID {
                case "home":
                    homeGridView
                case "ai":
                    aiSharedTabView
                case "settings":
                    NotchSettingsView(registry: viewModel.registry, onRelayout: onRequestRelayout)
                default:
                    if let tab = viewModel.registry.tabs.first(where: { $0.tabID == viewModel.selectedTabID }) {
                        tab.makeTabView()
                    } else {
                        homeGridView
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var topTabBar: some View {
        HStack(spacing: 6) {
            tabButton(id: "home", title: "Home", icon: "square.grid.2x2")
            tabButton(id: "ai", title: "AI", icon: "sparkles")

            ForEach(viewModel.registry.tabs, id: \.tabID) { tab in
                tabButton(id: tab.tabID, title: tab.tabTitle, icon: tab.tabIcon)
            }

            Spacer()

            tabButton(id: "settings", title: "Settings", icon: "gearshape")

            Button(action: onRequestCollapse) {
                Image(systemName: "chevron.up")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
        }
    }

    private func tabButton(id: String, title: String, icon: String) -> some View {
        let isSelected = viewModel.selectedTabID == id
        return Button {
            viewModel.selectedTabID = id
            onRequestRelayout()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(isSelected ? .white : .white.opacity(0.65))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isSelected ? Color.white.opacity(0.18) : Color.clear, in: Capsule())
        }
        .buttonStyle(.plain)
    }

    private var homeGridView: some View {
        ScrollView {
            let cards = viewModel.registry.homeCards
            if cards.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 26))
                        .foregroundStyle(.white.opacity(0.5))
                    Text("No active Home cards")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))
                    Text("Enable modules in Settings to populate your dashboard.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.6))
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 12),
                        GridItem(.flexible(), spacing: 12)
                    ],
                    spacing: 12
                ) {
                    ForEach(cards, id: \.id) { provider in
                        provider.makeHomeCardView()
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(14)
            }
        }
    }

    private var aiSharedTabView: some View {
        ScrollView {
            let sections = viewModel.registry.tabSections(for: .ai)
            if sections.isEmpty {
                Text("Enable AI Usage or Agent Activity in Settings.")
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                VStack(spacing: 12) {
                    ForEach(sections, id: \.id) { section in
                        section.makeSectionView()
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(14)
            }
        }
    }

    private func handleHoverChange(_ hovering: Bool) {
        hoverWorkItem?.cancel()
        guard viewModel.presentation != .expanded else { return }
        guard viewModel.registry.settings.hoverToOpenEnabled else { return }

        if hovering {
            let work = DispatchWorkItem {
                guard viewModel.presentation == .collapsed else { return }
                if let first = viewModel.registry.liveActivities.visibleActivities.first,
                   viewModel.registry.peekView(for: first) != nil {
                    onRequestPeek(true)
                }
            }
            hoverWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
        } else if viewModel.presentation == .peek {
            onRequestPeek(false)
        }
    }

    private func color(for name: String) -> Color {
        switch name {
        case "green": return .green
        case "orange": return .orange
        case "red": return .red
        case "purple": return .purple
        case "blue": return .blue
        default: return .accentColor
        }
    }
}
