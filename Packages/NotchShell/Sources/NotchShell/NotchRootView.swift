import NotchCoreKit
import SwiftUI

public struct NotchRootView: View {
    @Bindable var viewModel: NotchShellViewModel
    let shadowHorizontalPadding: CGFloat
    let shadowBottomPadding: CGFloat
    let onRequestExpand: (String?) -> Void
    let onRequestCollapse: () -> Void
    let onRequestPeek: (Bool) -> Void
    let onRequestRelayout: () -> Void

    @State private var hoverWorkItem: DispatchWorkItem?

    public init(
        viewModel: NotchShellViewModel,
        shadowHorizontalPadding: CGFloat = 24,
        shadowBottomPadding: CGFloat = 28,
        onRequestExpand: @escaping (String?) -> Void,
        onRequestCollapse: @escaping () -> Void,
        onRequestPeek: @escaping (Bool) -> Void,
        onRequestRelayout: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self.shadowHorizontalPadding = shadowHorizontalPadding
        self.shadowBottomPadding = shadowBottomPadding
        self.onRequestExpand = onRequestExpand
        self.onRequestCollapse = onRequestCollapse
        self.onRequestPeek = onRequestPeek
        self.onRequestRelayout = onRequestRelayout
    }

    private var hasDropdownSurface: Bool {
        viewModel.presentation != .collapsed || viewModel.registry.liveActivities.activeOverlay != nil
    }

    private var metrics: NotchDisplayMetrics {
        viewModel.displayMetrics
    }

    public var body: some View {
        let isHardware = metrics.hasHardwareNotch
        let bottomRadius: CGFloat = viewModel.presentation == .expanded ? 24 : (hasDropdownSurface ? 20 : 12)
        let topEarRadius: CGFloat = isHardware ? NotchGeometry.earWidth : 0

        Group {
            if isHardware {
                notchBodyContent
                    .background(Color.black, in: NotchShape(topCornerRadius: topEarRadius, bottomCornerRadius: bottomRadius))
                    .clipShape(NotchShape(topCornerRadius: topEarRadius, bottomCornerRadius: bottomRadius))
                    .shadow(
                        color: hasDropdownSurface ? .black.opacity(0.65) : .clear,
                        radius: hasDropdownSurface ? 18 : 0,
                        y: hasDropdownSurface ? 10 : 0
                    )
            } else {
                let pillShape = RoundedRectangle(cornerRadius: bottomRadius, style: .continuous)
                notchBodyContent
                    .background(Color.black, in: pillShape)
                    .clipShape(pillShape)
                    .overlay {
                        pillShape.strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
                    }
                    .shadow(
                        color: .black.opacity(hasDropdownSurface ? 0.60 : 0.35),
                        radius: hasDropdownSurface ? 18 : 8,
                        y: hasDropdownSurface ? 10 : 4
                    )
            }
        }
        .padding(.horizontal, hasDropdownSurface ? shadowHorizontalPadding : 0)
        .padding(.bottom, hasDropdownSurface ? shadowBottomPadding : 0)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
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
    private var notchBodyContent: some View {
        VStack(spacing: 0) {
            if viewModel.presentation == .expanded {
                expandedContent
            } else {
                collapsedAndOverlayContent
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private var collapsedAndOverlayContent: some View {
        let activities = viewModel.registry.liveActivities.visibleActivities
        let earPad: CGFloat = metrics.hasHardwareNotch ? NotchGeometry.earWidth : 0

        VStack(spacing: 0) {
            // Top bar aligned pixel-for-pixel with hardware notch height
            Group {
                if metrics.hasHardwareNotch {
                    hardwareNotchCollapsedRow(activities: activities)
                } else {
                    virtualPillCollapsedRow(activities: activities)
                }
            }
            .frame(height: metrics.hardwareNotchHeight)
            .padding(.horizontal, earPad)
            .contentShape(Rectangle())
            .onTapGesture {
                onRequestExpand(nil)
            }

            if let overlay = viewModel.registry.liveActivities.activeOverlay {
                overlay.viewFactory()
                    .padding(.horizontal, earPad + 14)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
            } else if viewModel.presentation == .peek,
                      let first = activities.first,
                      let peekView = viewModel.registry.peekView(for: first) {
                peekView
                    .padding(.horizontal, earPad + 14)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
            }
        }
    }

    /// Splits Live Activities cleanly to the LEFT and RIGHT wings flanking the physical webcam cutout.
    @ViewBuilder
    private func hardwareNotchCollapsedRow(activities: [LiveActivityItem]) -> some View {
        if let primary = activities.first {
            HStack(spacing: 0) {
                // LEFT WING: primary icon + optional secondary icons
                HStack(spacing: 6) {
                    Image(systemName: primary.iconSystemName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(color(for: primary.accentColorName))
                    ForEach(activities.dropFirst()) { extra in
                        Image(systemName: extra.iconSystemName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(color(for: extra.accentColorName))
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity, alignment: .leading)

                // CENTER GAP: reserved strictly for the physical MacBook camera
                Color.clear
                    .frame(width: metrics.hardwareNotchWidth)

                // RIGHT WING: compact title / status badge
                HStack(spacing: 5) {
                    Text(primary.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let subtitle = primary.subtitle {
                        Text(subtitle)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(color(for: primary.accentColorName))
                            .lineLimit(1)
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 12)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            // Idle hardware notch: completely seamless pitch-black silhouette
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func virtualPillCollapsedRow(activities: [LiveActivityItem]) -> some View {
        HStack(spacing: 8) {
            if let primary = activities.first {
                Image(systemName: primary.iconSystemName)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color(for: primary.accentColorName))
                Text(primary.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let subtitle = primary.subtitle {
                    Text(subtitle)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white.opacity(0.65))
                }
            } else {
                Circle()
                    .fill(Color.green.opacity(0.85))
                    .frame(width: 6, height: 6)
                Text(AppBranding.displayName)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.82))
            }
        }
        .padding(.horizontal, 14)
    }

    private var expandedContent: some View {
        let earPad: CGFloat = metrics.hasHardwareNotch ? NotchGeometry.earWidth : 0
        let topSafeHeight: CGFloat = metrics.hasHardwareNotch ? max(metrics.hardwareNotchHeight, 32) : 8

        return VStack(spacing: 0) {
            // Keep top strip completely clear of the physical webcam on notched Macs
            Color.clear
                .frame(height: topSafeHeight)

            topTabBar
                .padding(.horizontal, earPad + 14)
                .padding(.top, 4)
                .padding(.bottom, 10)

            Rectangle()
                .fill(Color.white.opacity(0.10))
                .frame(height: 0.5)
                .padding(.horizontal, earPad + 12)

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
            .padding(.horizontal, earPad)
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
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(0.10), in: Circle())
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
            .foregroundStyle(isSelected ? .white : .white.opacity(0.6))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(isSelected ? Color.white.opacity(0.16) : Color.clear, in: Capsule())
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
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                            }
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
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                            }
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
