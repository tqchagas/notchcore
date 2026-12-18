import AppKit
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
        viewModel.presentation != .collapsed
            || viewModel.registry.liveActivities.activeOverlay != nil
            || viewModel.registry.liveActivities.activeToast != nil
    }

    private var metrics: NotchDisplayMetrics {
        viewModel.displayMetrics
    }

    private var surfaceFill: LinearGradient {
        if hasDropdownSurface {
            return LinearGradient(
                colors: [
                    Color.black,
                    Color.black,
                    Color(red: 0.055, green: 0.055, blue: 0.065)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(colors: [.black, .black], startPoint: .top, endPoint: .bottom)
    }

    public var body: some View {
        let isHardware = metrics.hasHardwareNotch
        let bottomRadius: CGFloat = viewModel.presentation == .expanded ? 24 : (hasDropdownSurface ? 20 : 12)
        let topEarRadius: CGFloat = isHardware ? NotchGeometry.earWidth : 0

        Group {
            if isHardware {
                let shape = NotchShape(topCornerRadius: topEarRadius, bottomCornerRadius: bottomRadius)
                notchBodyContent
                    .background(surfaceFill, in: shape)
                    .clipShape(shape)
                    .overlay {
                        if hasDropdownSurface {
                            shape.stroke(Color.white.opacity(0.13), lineWidth: 0.75)
                        }
                    }
                    .shadow(
                        color: hasDropdownSurface ? .black.opacity(0.68) : .clear,
                        radius: hasDropdownSurface ? 20 : 0,
                        y: hasDropdownSurface ? 10 : 0
                    )
            } else {
                let pillShape = RoundedRectangle(cornerRadius: bottomRadius, style: .continuous)
                notchBodyContent
                    .background(surfaceFill, in: pillShape)
                    .clipShape(pillShape)
                    .overlay {
                        pillShape.strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75)
                    }
                    .shadow(
                        color: .black.opacity(hasDropdownSurface ? 0.62 : 0.35),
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
        .onChange(of: viewModel.registry.liveActivities.activeToast?.id) { _, _ in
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
                viewModel.registry.liveActivities.dismissToast()
                onRequestExpand(nil)
            }

            if let overlay = viewModel.registry.liveActivities.activeOverlay {
                overlay.viewFactory()
                    .padding(.horizontal, earPad + 14)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
            } else if let toast = viewModel.registry.liveActivities.activeToast {
                NotchToastBannerView(toast: toast) {
                    let target = toast.targetTabID
                    viewModel.registry.liveActivities.dismissToast()
                    onRequestExpand(target)
                }
                .onHover { hovering in
                    viewModel.registry.liveActivities.setToastHovered(hovering)
                }
                .padding(.horizontal, earPad + 14)
                .padding(.top, 6)
                .padding(.bottom, 12)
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
        if let primary = activities.first, !hasDropdownSurface {
            HStack(spacing: 0) {
                // LEFT WING: circular artwork or tinted badge
                HStack(spacing: 6) {
                    if let artData = primary.artworkData, let nsImage = NSImage(data: artData) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 20, height: 20)
                            .clipShape(Circle())
                    } else {
                        Image(systemName: primary.iconSystemName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(color(for: primary.accentColorName))
                            .frame(width: 20, height: 20)
                            .background(color(for: primary.accentColorName).opacity(0.22), in: Circle())
                    }

                    Text(primary.title)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.leading, 10)
                .padding(.trailing, 8)
                .frame(maxWidth: .infinity, alignment: .leading)

                // CENTER GAP: reserved strictly for the physical MacBook camera
                Color.clear
                    .frame(width: metrics.hardwareNotchWidth)

                // RIGHT WING: animated equalizer / status + secondary activity capsules
                HStack(spacing: 7) {
                    if primary.priority == .media && primary.isAnimated {
                        AudioEqualizerBars(color: .green)
                    } else if let subtitle = primary.subtitle {
                        Text(subtitle)
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundStyle(color(for: primary.accentColorName))
                            .lineLimit(1)
                    }

                    ForEach(activities.dropFirst()) { extra in
                        HStack(spacing: 4) {
                            Image(systemName: extra.iconSystemName)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(color(for: extra.accentColorName))
                            if let sub = extra.subtitle ?? Optional(extra.title) {
                                Text(sub)
                                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.white.opacity(0.10), in: Capsule())
                    }
                }
                .padding(.leading, 8)
                .padding(.trailing, 10)
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            // Idle hardware notch or while toast/peek dropdown is visible: pure black top bar
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func virtualPillCollapsedRow(activities: [LiveActivityItem]) -> some View {
        HStack(spacing: 8) {
            if let primary = activities.first {
                if let artData = primary.artworkData, let nsImage = NSImage(data: artData) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 18, height: 18)
                        .clipShape(Circle())
                } else {
                    Image(systemName: primary.iconSystemName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(color(for: primary.accentColorName))
                }
                Text(primary.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if primary.priority == .media && primary.isAnimated {
                    AudioEqualizerBars(color: .green)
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

        return VStack(spacing: 0) {
            // Notchy-style camera-flanking top header bar
            splitExpandedHeader
                .padding(.horizontal, earPad + 14)
                .padding(.top, metrics.hasHardwareNotch ? 6 : 10)
                .padding(.bottom, 10)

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

    private var splitExpandedHeader: some View {
        HStack(spacing: 0) {
            // LEFT OF CAMERA: single-line pill bar with active tab expanded & inactive icons
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    headerTabItem(id: "home", title: "Home", icon: "house.fill")
                    headerTabItem(id: "ai", title: "AI", icon: "sparkles")

                    ForEach(viewModel.registry.tabs, id: \.tabID) { tab in
                        headerTabItem(id: tab.tabID, title: tab.tabTitle, icon: tab.tabIcon)
                    }
                }
                .padding(3)
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(Color.white.opacity(0.08), in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // CENTER: physical webcam cutout gap on notched Macs
            if metrics.hasHardwareNotch {
                Color.clear
                    .frame(width: max(metrics.hardwareNotchWidth - 20, 140), height: 30)
            } else {
                Spacer(minLength: 12)
            }

            // RIGHT OF CAMERA: circular utility action buttons (Detach, Pin, Settings, Collapse)
            HStack(spacing: 7) {
                headerCircleButton(
                    icon: "arrow.up.right.square",
                    active: viewModel.detachManager.isDetached(viewModel.selectedTabID),
                    helpText: "Pop tab out to Menu Bar"
                ) {
                    detachCurrentTab()
                }

                headerCircleButton(
                    icon: viewModel.isPinnedOpen ? "pin.fill" : "pin",
                    active: viewModel.isPinnedOpen,
                    helpText: "Pin notch open"
                ) {
                    viewModel.isPinnedOpen.toggle()
                }

                headerCircleButton(
                    icon: "gearshape.fill",
                    active: viewModel.selectedTabID == "settings",
                    helpText: "Settings"
                ) {
                    viewModel.selectedTabID = (viewModel.selectedTabID == "settings") ? "home" : "settings"
                    onRequestRelayout()
                }

                headerCircleButton(
                    icon: "chevron.up",
                    active: false,
                    helpText: "Collapse notch"
                ) {
                    viewModel.isPinnedOpen = false
                    onRequestCollapse()
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(height: 32)
    }

    private func headerTabItem(id: String, title: String, icon: String) -> some View {
        let isSelected = viewModel.selectedTabID == id
        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.82)) {
                viewModel.selectedTabID = id
            }
            onRequestRelayout()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .semibold))
                if isSelected {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(isSelected ? .white : .white.opacity(0.68))
            .padding(.horizontal, isSelected ? 10 : 7)
            .frame(height: 24)
            .background(isSelected ? Color.white.opacity(0.20) : Color.clear, in: Capsule())
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .help(title)
    }

    private func headerCircleButton(icon: String, active: Bool, helpText: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? .white : .white.opacity(0.75))
                .frame(width: 28, height: 28)
                .background(active ? Color.white.opacity(0.24) : Color.white.opacity(0.10), in: Circle())
        }
        .buttonStyle(.plain)
        .help(helpText)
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
                            .padding(14)
                            .frame(maxWidth: .infinity, minHeight: 118, alignment: .topLeading)
                            .background(Color(red: 0.145, green: 0.145, blue: 0.155), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                            }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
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
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(red: 0.145, green: 0.145, blue: 0.155), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                            }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
    }

    private func detachCurrentTab() {
        let id = viewModel.selectedTabID
        switch id {
        case "home":
            viewModel.detachManager.toggleDetach(tabID: "home", title: "Home", iconSystemName: "square.grid.2x2", content: AnyView(homeGridView))
        case "ai":
            viewModel.detachManager.toggleDetach(tabID: "ai", title: "AI Usage", iconSystemName: "sparkles", content: AnyView(aiSharedTabView))
        case "settings":
            viewModel.detachManager.toggleDetach(
                tabID: "settings",
                title: "Settings",
                iconSystemName: "gearshape",
                content: AnyView(NotchSettingsView(registry: viewModel.registry, onRelayout: onRequestRelayout))
            )
        default:
            if let tab = viewModel.registry.tabs.first(where: { $0.tabID == id }) {
                viewModel.detachManager.toggleDetach(tabID: tab.tabID, title: tab.tabTitle, iconSystemName: tab.tabIcon, content: tab.makeTabView())
            }
        }
    }

    private func handleHoverChange(_ hovering: Bool) {
        hoverWorkItem?.cancel()
        guard viewModel.presentation != .expanded else { return }
        guard viewModel.registry.settings.hoverToOpenEnabled else { return }
        guard viewModel.registry.liveActivities.activeToast == nil else { return }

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

private struct NotchToastBannerView: View {
    let toast: NotchToast
    let onTap: () -> Void

    private var accentColor: Color {
        switch toast.accentColorName {
        case "green": return .green
        case "orange": return .orange
        case "red": return .red
        case "purple": return .purple
        case "blue": return .blue
        default: return .accentColor
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                Image(systemName: toast.iconSystemName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 34, height: 34)
                    .background(accentColor.opacity(0.22), in: Circle())

                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let subtitle = toast.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    }
                }

                Spacer()

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct AudioEqualizerBars: View {
    let color: Color
    @State private var animate = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1)
                    .fill(color)
                    .frame(width: 2.2, height: animate ? heights[idx].high : heights[idx].low)
                    .animation(
                        .easeInOut(duration: durations[idx]).repeatForever(autoreverses: true),
                        value: animate
                    )
            }
        }
        .frame(height: 14)
        .onAppear { animate = true }
    }

    private let heights: [(low: CGFloat, high: CGFloat)] = [
        (4, 12), (7, 14), (3, 11), (6, 13)
    ]
    private let durations: [Double] = [0.42, 0.56, 0.38, 0.49]
}
