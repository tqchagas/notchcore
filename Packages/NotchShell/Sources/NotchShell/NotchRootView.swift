import AppKit
import NotchCoreKit
import SwiftUI

private struct DockTabItem: Identifiable {
    let id: String
    let title: String
    let icon: String
    let usesAgentsGradient: Bool
}

public struct NotchRootView: View {
    @Bindable var viewModel: NotchShellViewModel
    let shadowHorizontalPadding: CGFloat
    let shadowBottomPadding: CGFloat
    let onRequestExpand: (String?) -> Void
    let onRequestCollapse: () -> Void
    let onRequestPeek: (Bool) -> Void
    let onRequestRelayout: () -> Void

    @State private var hoverWorkItem: DispatchWorkItem?
    @State private var showLookQuickBar: Bool = false
    @State private var aiSubView: Int = 0 // 0 = Quotas, 1 = Progress
    @State private var hoveredDockTabID: String?
    @Namespace private var dockHighlightNamespace

    public init(
        viewModel: NotchShellViewModel,
        shadowHorizontalPadding: CGFloat = 24,
        shadowBottomPadding: CGFloat = 24,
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

    private var appearance: NotchAppearanceMode {
        viewModel.registry.settings.appearanceMode
    }

    private var accentPreset: NotchAccentPreset {
        viewModel.registry.settings.accentPreset
    }

    private var accentColor: Color {
        NotchTheme.accent(for: accentPreset)
    }

    private var hasDropdownSurface: Bool {
        viewModel.presentation != .collapsed
            || viewModel.registry.liveActivities.activeOverlay != nil
            || viewModel.registry.liveActivities.activeToast != nil
    }

    private var metrics: NotchDisplayMetrics {
        viewModel.displayMetrics
    }

    private var hasDetachedMiniIsland: Bool {
        viewModel.presentation == .collapsed
            && !hasDropdownSurface
            && viewModel.registry.liveActivities.visibleActivities.count >= 2
    }

    private var targetBodySize: CGSize {
        let settings = viewModel.registry.settings
        let activities = viewModel.registry.liveActivities.visibleActivities
        let collapsedMain = NotchGeometry.collapsedMainBodySize(
            metrics: metrics,
            hasPrimaryActivity: !activities.isEmpty,
            compactWings: activities.first?.compactTitleHidden ?? false
        )
        if let overlay = viewModel.registry.liveActivities.activeOverlay, viewModel.presentation != .expanded {
            let isCompactHUD = overlay.id.hasPrefix("hud-")
            let isSlimApproval = overlay.priority == .criticalApproval && !overlay.requiresKeyFocus
            let overlayWidth: CGFloat = isCompactHUD ? 360 : (isSlimApproval ? 470 : 460)
            let overlayExtraHeight: CGFloat = isCompactHUD ? 48 : (isSlimApproval ? 76 : 132)
            return CGSize(
                width: max(collapsedMain.width, overlayWidth),
                height: metrics.hardwareNotchHeight + overlayExtraHeight
            )
        }
        if viewModel.registry.liveActivities.activeToast != nil && viewModel.presentation != .expanded {
            return CGSize(
                width: max(collapsedMain.width, max(metrics.hardwareNotchWidth + 210, 410)),
                height: metrics.hardwareNotchHeight + 70
            )
        }
        switch viewModel.presentation {
        case .collapsed:
            return collapsedMain
        case .peek:
            return CGSize(
                width: max(collapsedMain.width, max(metrics.hardwareNotchWidth + 190, 390)),
                height: metrics.hardwareNotchHeight + 76
            )
        case .expanded:
            let maxW = max(480, metrics.screenFrame.width - shadowHorizontalPadding * 2 - 24)
            let maxH = max(300, metrics.screenFrame.height - NotchWindowController.floatingDockReserveHeight - shadowBottomPadding - 48)
            return CGSize(
                width: min(max(CGFloat(settings.expandedWidth), 840), maxW),
                height: min(max(CGFloat(settings.expandedHeight), 360), maxH)
            )
        }
    }

    private var dockTabs: [DockTabItem] {
        var items: [DockTabItem] = [
            DockTabItem(id: "home", title: "Home", icon: "house", usesAgentsGradient: false)
        ]
        if viewModel.registry.tabs.contains(where: { $0.tabID == "music" }) {
            items.append(DockTabItem(id: "music", title: "Music", icon: "play.fill", usesAgentsGradient: false))
        }
        items.append(contentsOf: [
            DockTabItem(id: "ai", title: "Agents", icon: "sparkles", usesAgentsGradient: true),
            DockTabItem(id: "tools", title: "Tools", icon: "square.grid.2x2", usesAgentsGradient: false)
        ])
        let preferredOrder: [(id: String, title: String, icon: String)] = [
            ("clipboard", "Clipboard", "doc.on.clipboard"),
            ("processes", "Kill", "xmark.octagon"),
            ("shelf", "Captures", "photo")
        ]
        for entry in preferredOrder {
            if viewModel.registry.tabs.contains(where: { $0.tabID == entry.id }) {
                items.append(DockTabItem(id: entry.id, title: entry.title, icon: entry.icon, usesAgentsGradient: false))
            }
        }
        return items
    }

    public var body: some View {
        let isHardware = metrics.hasHardwareNotch
        let bottomRadius: CGFloat = viewModel.presentation == .expanded ? 24 : (hasDropdownSurface ? 20 : 12)
        let topEarRadius: CGFloat = isHardware ? NotchGeometry.earWidth : 0
        let bodySize = targetBodySize
        let borderGradient = (appearance == .liquidGlass && hasDropdownSurface)
            ? NotchTheme.liquidGlassBorderGradient
            : NotchTheme.housingBorderGradient

        let secondaryActivity: LiveActivityItem? = hasDetachedMiniIsland
            ? viewModel.registry.liveActivities.visibleActivities.dropFirst().first
            : nil

        VStack(spacing: 10) {
            HStack(alignment: .center, spacing: 0) {
                if secondaryActivity != nil {
                    Color.clear
                        .frame(width: NotchGeometry.detachedIslandSlotWidth, height: metrics.hardwareNotchHeight)
                        .allowsHitTesting(false)
                }

                Group {
                    if isHardware {
                        let shape = NotchShape(topCornerRadius: topEarRadius, bottomCornerRadius: bottomRadius)
                        notchBodyContent
                            .frame(width: bodySize.width, height: bodySize.height, alignment: .top)
                            .background {
                                NotchHousingBackdrop(
                                    mode: appearance,
                                    hasDropdownSurface: hasDropdownSurface,
                                    hardwareBezelHeight: metrics.hardwareNotchHeight
                                )
                            }
                            .clipShape(shape)
                            .overlay {
                                if hasDropdownSurface {
                                    shape.stroke(borderGradient, lineWidth: 0.85)
                                }
                            }
                            .shadow(
                                color: hasDropdownSurface ? .black.opacity(appearance == .liquidGlass ? 0.52 : 0.72) : .clear,
                                radius: hasDropdownSurface ? 22 : 0,
                                y: hasDropdownSurface ? 12 : 0
                            )
                    } else {
                        let pillShape = RoundedRectangle(cornerRadius: bottomRadius, style: .continuous)
                        notchBodyContent
                            .frame(width: bodySize.width, height: bodySize.height, alignment: .top)
                            .background {
                                NotchHousingBackdrop(
                                    mode: appearance,
                                    hasDropdownSurface: hasDropdownSurface,
                                    hardwareBezelHeight: metrics.hardwareNotchHeight
                                )
                            }
                            .clipShape(pillShape)
                            .overlay {
                                pillShape.strokeBorder(borderGradient, lineWidth: 0.85)
                            }
                            .shadow(
                                color: .black.opacity(hasDropdownSurface ? 0.62 : 0.35),
                                radius: hasDropdownSurface ? 20 : 8,
                                y: hasDropdownSurface ? 10 : 4
                            )
                    }
                }

                if let secondaryActivity {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: NotchGeometry.detachedIslandGap, height: metrics.hardwareNotchHeight)
                            .allowsHitTesting(false)
                        detachedMiniIslandView(for: secondaryActivity)
                    }
                    .transition(.opacity.combined(with: .scale(scale: 0.72)))
                }
            }

            // FLOATING DETACHED BOTTOM DOCK PILL (NotchClippy signature navigation)
            if viewModel.presentation == .expanded {
                floatingBottomDockPill
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .move(edge: .top)).combined(with: .scale(scale: 0.94)),
                        removal: .opacity.combined(with: .scale(scale: 0.94))
                    ))
            }
        }
        .environment(\.notchAppearance, appearance)
        .environment(\.notchAccent, accentPreset)
        .animation(NotchTheme.morphSpring, value: bodySize)
        .animation(NotchTheme.morphSpring, value: hasDetachedMiniIsland)
        .animation(NotchTheme.morphSpring, value: viewModel.presentation)
        .animation(NotchTheme.toastSpring, value: viewModel.registry.liveActivities.activeToast?.id)
        .animation(NotchTheme.toastSpring, value: viewModel.registry.liveActivities.activeOverlay?.id)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .preferredColorScheme(.dark)
        .onHover { hovering in
            handleHoverChange(hovering)
        }
        .onDisappear {
            hoverWorkItem?.cancel()
            hoverWorkItem = nil
        }
        .onChange(of: viewModel.presentation) { _, newState in
            if newState == .expanded {
                hoverWorkItem?.cancel()
                hoverWorkItem = nil
            }
        }
        .onChange(of: viewModel.registry.liveActivities.visibleActivities.count) { _, _ in
            onRequestRelayout()
        }
        .onChange(of: viewModel.registry.liveActivities.visibleActivities.first?.id) { _, _ in
            if viewModel.presentation == .peek {
                let first = viewModel.registry.liveActivities.visibleActivities.first
                if first == nil || (first.flatMap { viewModel.registry.peekView(for: $0) } == nil) {
                    onRequestPeek(false)
                }
            }
            onRequestRelayout()
        }
        .onChange(of: viewModel.registry.liveActivities.activeOverlay?.id) { _, _ in
            onRequestRelayout()
        }
        .onChange(of: viewModel.registry.liveActivities.activeToast?.id) { _, _ in
            onRequestRelayout()
        }
    }

    // MARK: - Floating Detached Bottom Dock Pill (NotchClippy Images 1–4)

    private var floatingBottomDockPill: some View {
        HStack(spacing: 2) {
            ForEach(dockTabs) { tab in
                let isSelected = viewModel.selectedTabID == tab.id
                let isHovered = hoveredDockTabID == tab.id
                let needsAttention = viewModel.registry.tabNeedsAttention(tab.id)

                Button {
                    withAnimation(NotchTheme.snappySpring) {
                        viewModel.selectedTabID = tab.id
                        showLookQuickBar = false
                    }
                    onRequestRelayout()
                } label: {
                    HStack(spacing: 6) {
                        ZStack(alignment: .topTrailing) {
                            Image(systemName: tab.icon)
                                .font(.system(size: 13, weight: .semibold))
                            if needsAttention {
                                Circle()
                                    .fill(NotchTheme.amber)
                                    .frame(width: 6.5, height: 6.5)
                                    .overlay {
                                        Circle().strokeBorder(Color.black, lineWidth: 1)
                                    }
                                    .offset(x: 4, y: -3)
                            }
                        }

                        if isSelected {
                            Text(tab.title)
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                    }
                    .foregroundStyle(dockForeground(for: tab, isSelected: isSelected))
                    .padding(.horizontal, isSelected ? 14 : 12)
                    .frame(minWidth: isSelected ? nil : 42, minHeight: 34)
                    .background {
                        if isSelected {
                            if tab.usesAgentsGradient {
                                Capsule()
                                    .fill(NotchTheme.agentsGradient)
                                    .matchedGeometryEffect(id: "dock-active-pill", in: dockHighlightNamespace)
                            } else {
                                Capsule()
                                    .fill(accentColor)
                                    .matchedGeometryEffect(id: "dock-active-pill", in: dockHighlightNamespace)
                            }
                        } else if isHovered {
                            Capsule()
                                .fill(Color.white.opacity(0.11))
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .contentShape(Capsule())
                .onHover { hovering in
                    withAnimation(.easeOut(duration: 0.12)) {
                        if hovering {
                            hoveredDockTabID = tab.id
                        } else if hoveredDockTabID == tab.id {
                            hoveredDockTabID = nil
                        }
                    }
                }
                .help(tab.title)
            }
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background {
            if appearance == .liquidGlass {
                ZStack {
                    VisualEffectBackground(material: .hudWindow, blendingMode: .behindWindow)
                    Color.black.opacity(0.45)
                }
                .clipShape(Capsule())
            } else {
                Capsule().fill(Color(red: 0.04, green: 0.04, blue: 0.05))
            }
        }
        .overlay {
            Capsule()
                .strokeBorder(
                    Color.white.opacity(appearance == .liquidGlass ? 0.24 : 0.14),
                    lineWidth: 0.75
                )
        }
        .shadow(color: .black.opacity(0.55), radius: 14, y: 6)
    }

    private func dockForeground(for tab: DockTabItem, isSelected: Bool) -> Color {
        if isSelected {
            if tab.usesAgentsGradient { return .white }
            return NotchTheme.accentForeground(for: accentPreset)
        }
        if tab.usesAgentsGradient {
            return Color(red: 0.85, green: 0.56, blue: 0.98)
        }
        return Color.white.opacity(0.72)
    }

    @ViewBuilder
    private var notchBodyContent: some View {
        ZStack(alignment: .top) {
            if viewModel.presentation == .expanded {
                expandedContent
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top)),
                        removal: .opacity
                    ))
            } else {
                collapsedAndOverlayContent
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    // MARK: - Collapsed & Live Activity / Overlay / Toast Surface

    @ViewBuilder
    private var collapsedAndOverlayContent: some View {
        let activities = viewModel.registry.liveActivities.visibleActivities
        let earPad: CGFloat = metrics.hasHardwareNotch ? NotchGeometry.earWidth : 0

        VStack(spacing: 0) {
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
                    .padding(.horizontal, earPad + 16)
                    .padding(.top, 5)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            } else if let toast = viewModel.registry.liveActivities.activeToast {
                NotchToastBannerView(toast: toast) {
                    let target = toast.targetTabID
                    viewModel.registry.liveActivities.dismissToast()
                    onRequestExpand(target)
                }
                .onHover { hovering in
                    viewModel.registry.liveActivities.setToastHovered(hovering)
                }
                .padding(.horizontal, earPad + 16)
                .padding(.top, 5)
                .padding(.bottom, 12)
                .transition(.opacity.combined(with: .move(edge: .top)))
            } else if viewModel.presentation == .peek,
                      let first = activities.first,
                      let peekView = viewModel.registry.peekView(for: first) {
                peekView
                    .padding(.horizontal, earPad + 16)
                    .padding(.top, 5)
                    .padding(.bottom, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    @ViewBuilder
    private func detachedMiniIslandView(for item: LiveActivityItem) -> some View {
        let accent = NotchTheme.accent(named: item.accentColorName)
        let diameter = min(NotchGeometry.detachedIslandDiameter, metrics.hardwareNotchHeight)

        Button {
            viewModel.registry.liveActivities.dismissToast()
            let targetTab: String? = (item.moduleID == "now-playing") ? "music" : nil
            onRequestExpand(targetTab)
        } label: {
            ZStack {
                Circle()
                    .fill(Color.black)
                Circle()
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)

                if let artData = item.artworkData, let nsImage = NSImage(data: artData) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: diameter - 10, height: diameter - 10)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else if let brand = AIProviderBrand.fromIconName(item.iconSystemName) {
                    AIProviderBrandIcon(brand: brand, size: 15, color: brand == .antigravity ? nil : brand.brandColor)
                } else {
                    Image(systemName: item.iconSystemName)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(accent)
                }
            }
            .frame(width: diameter, height: diameter)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(item.title)
    }

    @ViewBuilder
    private func hardwareNotchCollapsedRow(activities: [LiveActivityItem]) -> some View {
        if let primary = activities.first, !hasDropdownSurface {
            let accent = NotchTheme.accent(named: primary.accentColorName)
            let earPad: CGFloat = NotchGeometry.earWidth
            let innerWidth = max(0, targetBodySize.width - (earPad * 2))
            let cameraGap = metrics.hardwareNotchWidth + 14
            let wingWidth = max(0, (innerWidth - cameraGap) / 2.0)

            HStack(spacing: 0) {
                HStack(spacing: 6) {
                    if primary.compactTitleHidden {
                        Image(systemName: primary.iconSystemName)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(accent)
                    } else if case .battery = primary.trailingAccessory {
                        Image(systemName: primary.iconSystemName)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(accent)
                        Text(primary.title)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    } else {
                        if let artData = primary.artworkData, let nsImage = NSImage(data: artData) {
                            Image(nsImage: nsImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 19, height: 19)
                                .clipShape(Circle())
                                .overlay {
                                    Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                                }
                        } else if let brand = AIProviderBrand.fromIconName(primary.iconSystemName) {
                            ZStack {
                                Circle()
                                    .fill(brand.brandColor.opacity(0.22))
                                AIProviderBrandIcon(
                                    brand: brand,
                                    size: 12,
                                    color: brand == .antigravity ? nil : (brand == .codex ? .white : brand.brandColor)
                                )
                            }
                            .frame(width: 20, height: 20)
                        } else {
                            Image(systemName: primary.iconSystemName)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(accent)
                                .frame(width: 19, height: 19)
                                .background(accent.opacity(0.22), in: Circle())
                        }

                        Text(primary.title)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.leading, primary.compactTitleHidden ? 12 : 10)
                .padding(.trailing, 4)
                .frame(width: wingWidth, alignment: .leading)
                .clipped()

                Color.clear
                    .frame(width: cameraGap)

                HStack(spacing: 5) {
                    collapsedTrailingContent(for: primary, accent: accent)
                }
                .padding(.leading, 4)
                .padding(.trailing, primary.compactTitleHidden ? 12 : 10)
                .frame(width: wingWidth, alignment: .trailing)
                .clipped()
            }
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func collapsedTrailingContent(for primary: LiveActivityItem, accent: Color) -> some View {
        switch primary.trailingAccessory {
        case let .battery(percent, isCharging):
            BatteryWingIndicator(percent: percent, isCharging: isCharging)
                .layoutPriority(1)
        case let .text(label):
            Text(label)
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(accent)
                .lineLimit(1)
                .layoutPriority(1)
        case .auto:
            if primary.priority == .media && primary.isAnimated {
                AudioEqualizerBars(color: NotchTheme.green)
                    .layoutPriority(1)
            } else if primary.priority == .activeAgent && primary.isAnimated {
                AgentActivityBadge(
                    elapsed: primary.subtitle,
                    brand: AIProviderBrand.fromIconName(primary.iconSystemName)
                )
                .layoutPriority(1)
            } else if let subtitle = primary.subtitle {
                Text(subtitle)
                    .font(.system(size: primary.compactTitleHidden ? 12 : 10.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .layoutPriority(1)
            }
        }
    }

    @ViewBuilder
    private func virtualPillCollapsedRow(activities: [LiveActivityItem]) -> some View {
        HStack(spacing: 8) {
            if let primary = activities.first {
                let accent = NotchTheme.accent(named: primary.accentColorName)
                if primary.compactTitleHidden {
                    Image(systemName: primary.iconSystemName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(accent)
                } else {
                    if let artData = primary.artworkData, let nsImage = NSImage(data: artData) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 18, height: 18)
                            .clipShape(Circle())
                    } else if let brand = AIProviderBrand.fromIconName(primary.iconSystemName) {
                        AIProviderBrandIcon(
                            brand: brand,
                            size: 13,
                            color: brand == .antigravity ? nil : (brand == .codex ? .white : brand.brandColor)
                        )
                    } else {
                        Image(systemName: primary.iconSystemName)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                    Text(primary.title)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Spacer(minLength: 6)
                collapsedTrailingContent(for: primary, accent: accent)
            } else {
                Circle()
                    .fill(accentColor)
                    .frame(width: 6, height: 6)
                Text(AppBranding.displayName)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.84))
            }
        }
        .padding(.horizontal, 14)
    }

    // MARK: - Expanded Surface (Clean Camera-Flanking Contextual Header + Content)

    private var expandedContent: some View {
        let earPad: CGFloat = metrics.hasHardwareNotch ? NotchGeometry.earWidth : 0

        return VStack(spacing: 0) {
            contextualTopHeader
                .padding(.horizontal, earPad + 14)
                .padding(.top, metrics.hasHardwareNotch ? 6 : 10)
                .padding(.bottom, 8)

            if showLookQuickBar {
                lookQuickBar
                    .padding(.horizontal, earPad + 14)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            if let overlay = viewModel.registry.liveActivities.activeOverlay,
               overlay.priority == .criticalApproval {
                overlay.viewFactory()
                    .padding(.horizontal, earPad + 14)
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            Group {
                switch viewModel.selectedTabID {
                case "home":
                    homeGridView
                case "ai":
                    aiAgentsHubView
                case "tools":
                    NotchToolsView(
                        registry: viewModel.registry,
                        onSelectTab: { tabID in
                            withAnimation(NotchTheme.snappySpring) {
                                viewModel.selectedTabID = tabID
                            }
                            onRequestRelayout()
                        },
                        onToggleLook: {
                            withAnimation(NotchTheme.snappySpring) {
                                viewModel.registry.settings.appearanceMode = (appearance == .black) ? .liquidGlass : .black
                            }
                        }
                    )
                case "settings":
                    NotchSettingsView(
                        registry: viewModel.registry,
                        onRelayout: onRequestRelayout,
                        onModuleDisabled: { tabID in
                            viewModel.detachManager.reattach(tabID: tabID)
                        }
                    )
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

    private var activeTitleAndIcon: (title: String, icon: String, tint: Color) {
        switch viewModel.selectedTabID {
        case "home": return ("Home", "paperclip", accentColor)
        case "ai": return ("Agents", "sparkles", NotchTheme.purple)
        case "tools": return ("Tools", "square.grid.2x2", accentColor)
        case "settings": return ("Settings", "gearshape.fill", .white)
        default:
            if let tab = viewModel.registry.tabs.first(where: { $0.tabID == viewModel.selectedTabID }) {
                return (tab.tabTitle, tab.tabIcon, accentColor)
            }
            return ("Home", "paperclip", accentColor)
        }
    }

    private var contextualTopHeader: some View {
        let earPad: CGFloat = metrics.hasHardwareNotch ? NotchGeometry.earWidth : 0
        let totalInnerWidth = targetBodySize.width - (earPad * 2) - 28
        let cameraSafeGap: CGFloat = metrics.hasHardwareNotch ? max(metrics.hardwareNotchWidth + 28, 210) : 16
        let sideWingWidth = max(180, (totalInnerWidth - cameraSafeGap) / 2.0)
        let meta = activeTitleAndIcon

        return HStack(spacing: 0) {
            // LEFT WING: Minimal contextual workspace identity (never touches physical camera)
            HStack(spacing: 8) {
                Image(systemName: meta.icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(meta.tint)
                Text(meta.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                if viewModel.selectedTabID == "ai" {
                    // Quotas / Progress sub-toggle right beside Agents title (Quotas first by default)
                    HStack(spacing: 2) {
                        Button {
                            withAnimation(NotchTheme.snappySpring) { aiSubView = 0 }
                        } label: {
                            Text("Quotas")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(aiSubView == 0 ? .white : NotchTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(aiSubView == 0 ? Color.white.opacity(0.14) : Color.clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(NotchTheme.snappySpring) { aiSubView = 1 }
                        } label: {
                            Text("Progress")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(aiSubView == 1 ? .white : NotchTheme.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(aiSubView == 1 ? Color.white.opacity(0.14) : Color.clear, in: Capsule())
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(2)
                    .background(Color.white.opacity(0.06), in: Capsule())
                }
            }
            .frame(width: sideWingWidth, alignment: .leading)
            .clipped()

            // CENTER: Guaranteed empty physical camera no-fly zone
            Color.clear
                .frame(width: cameraSafeGap, height: 28)

            // RIGHT WING: Live quota pills (on Agents) + compact NotchClippy-style icons
            HStack(spacing: 4.5) {
                if viewModel.selectedTabID == "ai" {
                    ForEach(viewModel.registry.headerQuotaBadges.prefix(2)) { badge in
                        Button {
                            withAnimation(NotchTheme.snappySpring) {
                                aiSubView = (aiSubView == 1) ? 0 : 1
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(badge.label)
                                    .foregroundStyle(NotchTheme.textSecondary)
                                Text("\(badge.percent)%")
                                    .foregroundStyle(badge.ratio >= 0.85 ? NotchTheme.amber : .white)
                            }
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 3.5)
                            .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Toggle AI Quotas breakdown")
                    }
                } else {
                    ForEach(viewModel.registry.headerQuickActions) { quick in
                        HeaderCircleButton(
                            icon: quick.iconSystemName,
                            active: quick.isActive,
                            activeTint: NotchTheme.accent(named: quick.activeAccentName),
                            helpText: quick.helpText,
                            action: quick.action
                        )
                    }
                }

                HeaderCircleButton(
                    icon: "magnifyingglass",
                    active: viewModel.selectedTabID == "palette",
                    activeTint: accentColor,
                    helpText: "Command Palette (⌃⌥K)"
                ) {
                    withAnimation(NotchTheme.snappySpring) {
                        viewModel.selectedTabID = (viewModel.selectedTabID == "palette") ? "home" : "palette"
                    }
                    onRequestRelayout()
                }

                HeaderCircleButton(
                    icon: "slider.horizontal.3",
                    active: showLookQuickBar,
                    activeTint: accentColor,
                    helpText: "Look (Black / Liquid Glass) & Accent"
                ) {
                    withAnimation(NotchTheme.snappySpring) {
                        showLookQuickBar.toggle()
                    }
                }

                HeaderCircleButton(
                    icon: "arrow.up.right.square",
                    active: viewModel.detachManager.isDetached(viewModel.selectedTabID),
                    activeTint: NotchTheme.blue,
                    helpText: "Detach tab to Menu Bar"
                ) {
                    detachCurrentTab()
                }

                HeaderCircleButton(
                    icon: viewModel.isPinnedOpen ? "pin.fill" : "pin",
                    active: viewModel.isPinnedOpen,
                    activeTint: NotchTheme.amber,
                    helpText: "Pin notch open"
                ) {
                    viewModel.isPinnedOpen.toggle()
                }

                HeaderCircleButton(
                    icon: "gearshape",
                    active: viewModel.selectedTabID == "settings",
                    activeTint: .white,
                    helpText: "Settings"
                ) {
                    withAnimation(NotchTheme.snappySpring) {
                        viewModel.selectedTabID = (viewModel.selectedTabID == "settings") ? "home" : "settings"
                        showLookQuickBar = false
                    }
                    onRequestRelayout()
                }

                HeaderCircleButton(
                    icon: "chevron.up",
                    active: false,
                    activeTint: .white,
                    helpText: "Collapse notch"
                ) {
                    viewModel.isPinnedOpen = false
                    onRequestCollapse()
                }
            }
            .frame(width: sideWingWidth, alignment: .trailing)
            .clipped()
        }
        .frame(height: 30)
    }

    /// 1-click Look & Accent switcher strip (Black / Liquid Glass + 6 Accent dots) directly inside the notch!
    private var lookQuickBar: some View {
        HStack(spacing: 10) {
            Text("Look")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NotchTheme.textSecondary)

            HStack(spacing: 4) {
                ForEach(NotchAppearanceMode.allCases) { mode in
                    let active = appearance == mode
                    Button(mode.displayName) {
                        withAnimation(NotchTheme.snappySpring) {
                            viewModel.registry.settings.appearanceMode = mode
                        }
                    }
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(active ? NotchTheme.accentForeground(for: accentPreset) : .white.opacity(0.8))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(active ? accentColor : Color.white.opacity(0.08), in: Capsule())
                    .buttonStyle(.plain)
                }
            }

            Divider()
                .frame(height: 14)
                .overlay(Color.white.opacity(0.14))

            Text("Accent")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(NotchTheme.textSecondary)

            HStack(spacing: 7) {
                ForEach(NotchAccentPreset.allCases) { preset in
                    let color = NotchTheme.accent(for: preset)
                    let active = accentPreset == preset
                    Button {
                        withAnimation(NotchTheme.snappySpring) {
                            viewModel.registry.settings.accentPreset = preset
                        }
                    } label: {
                        Circle()
                            .fill(color)
                            .frame(width: 15, height: 15)
                            .overlay {
                                if active {
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: 1.8)
                                        .padding(-2.5)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(preset.displayName)
                }
            }

            Spacer()

            Button {
                withAnimation(NotchTheme.snappySpring) { showLookQuickBar = false }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .frame(width: 22, height: 22)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 0.6)
        }
    }

    // MARK: - Home Grid & Agents Hub

    private var homeGridView: some View {
        ScrollView {
            let cards = viewModel.registry.homeCards
            if cards.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 26))
                        .foregroundStyle(NotchTheme.textTertiary)
                    Text("No active Home cards")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.85))
                    Text("Enable cards in Settings to customize your dashboard.")
                        .font(.caption)
                        .foregroundStyle(NotchTheme.textSecondary)
                }
                .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 11),
                        GridItem(.flexible(), spacing: 11),
                        GridItem(.flexible(), spacing: 11)
                    ],
                    spacing: 11
                ) {
                    ForEach(cards, id: \.id) { provider in
                        BentoCardSurface {
                            provider.makeHomeCardView()
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
            }
        }
    }

    private var aiAgentsHubView: some View {
        let sections = viewModel.registry.tabSections(for: .ai)
        let agentsSection = sections.first(where: { $0.id == "agent-activity" })
        let usageSection = sections.first(where: { $0.id == "ai-usage" })

        return ScrollView {
            VStack(spacing: 11) {
                if aiSubView == 0 {
                    if let usageSection {
                        BentoCardSurface(minHeight: 0) {
                            usageSection.makeSectionView()
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 2)
                    }
                    if let agentsSection {
                        agentsSection.makeSectionView()
                            .padding(.horizontal, 14)
                    }
                } else {
                    if let agentsSection {
                        agentsSection.makeSectionView()
                            .padding(.horizontal, 14)
                            .padding(.top, 2)
                    }
                    if let usageSection {
                        BentoCardSurface(minHeight: 0) {
                            usageSection.makeSectionView()
                        }
                        .padding(.horizontal, 14)
                    }
                }
            }
            .padding(.bottom, 14)
        }
    }

    private func detachCurrentTab() {
        let id = viewModel.selectedTabID
        let settings = viewModel.registry.settings
        switch id {
        case "home":
            let detachedHome = ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: 10)], spacing: 10) {
                    ForEach(viewModel.registry.homeCards, id: \.id) { provider in
                        BentoCardSurface {
                            provider.makeHomeCardView()
                        }
                    }
                }
                .padding(12)
            }
            viewModel.detachManager.toggleDetach(tabID: "home", title: "Home", iconSystemName: "square.grid.2x2", settings: settings, content: AnyView(detachedHome))
        case "ai":
            viewModel.detachManager.toggleDetach(tabID: "ai", title: "Agents & AI", iconSystemName: "sparkles", settings: settings, content: AnyView(aiAgentsHubView))
        case "tools":
            let toolsContent = NotchToolsView(
                registry: viewModel.registry,
                onSelectTab: { tabID in
                    onRequestExpand(tabID)
                },
                onToggleLook: {
                    withAnimation(NotchTheme.snappySpring) {
                        viewModel.registry.settings.appearanceMode = (appearance == .black) ? .liquidGlass : .black
                    }
                }
            )
            viewModel.detachManager.toggleDetach(tabID: "tools", title: "Tools", iconSystemName: "square.grid.2x2", settings: settings, content: AnyView(toolsContent))
        case "settings":
            viewModel.detachManager.toggleDetach(
                tabID: "settings",
                title: "Settings",
                iconSystemName: "gearshape",
                settings: settings,
                content: AnyView(NotchSettingsView(registry: viewModel.registry, onRelayout: onRequestRelayout))
            )
        default:
            if let tab = viewModel.registry.tabs.first(where: { $0.tabID == id }) {
                viewModel.detachManager.toggleDetach(tabID: tab.tabID, title: tab.tabTitle, iconSystemName: tab.tabIcon, settings: settings, content: tab.makeTabView())
            }
        }
    }

    private func handleHoverChange(_ hovering: Bool) {
        hoverWorkItem?.cancel()
        hoverWorkItem = nil

        if !hovering {
            if viewModel.presentation == .peek {
                onRequestPeek(false)
            }
            return
        }

        guard viewModel.presentation != .expanded else { return }
        guard viewModel.registry.settings.hoverToOpenEnabled else { return }
        guard viewModel.registry.liveActivities.activeToast == nil else { return }
        guard viewModel.registry.liveActivities.activeOverlay == nil else { return }

        let work = DispatchWorkItem {
            guard viewModel.presentation == .collapsed,
                  viewModel.registry.liveActivities.activeToast == nil,
                  viewModel.registry.liveActivities.activeOverlay == nil else { return }
            if let first = viewModel.registry.liveActivities.visibleActivities.first,
               viewModel.registry.peekView(for: first) != nil {
                onRequestPeek(true)
            }
        }
        hoverWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }
}

private struct BentoCardSurface<Content: View>: View {
    @Environment(\.notchAppearance) private var appearance
    let minHeight: CGFloat
    let content: Content
    @State private var isHovering = false

    init(minHeight: CGFloat = 136, @ViewBuilder content: () -> Content) {
        self.minHeight = minHeight
        self.content = content()
    }

    var body: some View {
        content
            .padding(13)
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .topLeading)
            .background(
                NotchTheme.cardFill(for: appearance, hovered: isHovering),
                in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                    .strokeBorder(NotchTheme.cardBorder(for: appearance), lineWidth: 0.75)
            }
            .animation(.easeOut(duration: 0.15), value: isHovering)
            .onHover { isHovering = $0 }
    }
}

private struct HeaderCircleButton: View {
    let icon: String
    let active: Bool
    let activeTint: Color
    let helpText: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(active ? (activeTint == .white ? .white : activeTint) : .white.opacity(isHovering ? 0.95 : 0.72))
                .frame(width: 24, height: 24)
                .background(
                    active
                        ? (activeTint == .white ? Color.white.opacity(0.22) : activeTint.opacity(0.24))
                        : Color.white.opacity(isHovering ? 0.15 : 0.075),
                    in: Circle()
                )
                .overlay {
                    Circle()
                        .strokeBorder(
                            active ? activeTint.opacity(0.45) : Color.white.opacity(0.08),
                            lineWidth: 0.5
                        )
                }
                .scaleEffect(isHovering ? 1.04 : 1.0)
                .animation(.easeOut(duration: 0.14), value: isHovering)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .contentShape(Circle())
        .help(helpText)
        .onHover { isHovering = $0 }
    }
}

private struct BatteryWingIndicator: View {
    let percent: Int
    let isCharging: Bool

    private var clampedPercent: Int {
        min(100, max(0, percent))
    }

    private var tint: Color {
        if clampedPercent <= 20 && !isCharging {
            return NotchTheme.red
        }
        return NotchTheme.green
    }

    var body: some View {
        HStack(spacing: 5) {
            Text("\(clampedPercent)%")
                .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                .monospacedDigit()
                .foregroundStyle(tint)
                .lineLimit(1)

            HStack(spacing: 1.5) {
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .strokeBorder(tint.opacity(0.55), lineWidth: 1)
                    RoundedRectangle(cornerRadius: 1.8, style: .continuous)
                        .fill(tint)
                        .frame(width: max(2, CGFloat(clampedPercent) / 100.0 * 16), height: 7)
                        .padding(.horizontal, 2)
                }
                .frame(width: 20, height: 11)

                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(tint.opacity(0.55))
                    .frame(width: 1.8, height: 4.5)
            }
        }
        .fixedSize()
    }
}

private struct CircularBatteryRing: View {
    let percent: Int

    private var clampedPercent: Int {
        min(100, max(0, percent))
    }

    private var tint: Color {
        clampedPercent <= 20 ? NotchTheme.red : NotchTheme.green
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(tint.opacity(0.22), lineWidth: 3)
            Circle()
                .trim(from: 0, to: CGFloat(clampedPercent) / 100.0)
                .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(clampedPercent)")
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(tint)
        }
        .frame(width: 34, height: 34)
    }
}

private struct NotchToastBannerView: View {
    let toast: NotchToast
    let onTap: () -> Void
    @State private var isHovering = false

    private var accentColor: Color {
        NotchTheme.accent(named: toast.accentColorName)
    }

    private var isDeviceRingBanner: Bool {
        if case .batteryRing = toast.trailingStyle { return true }
        return false
    }

    private var isFinishedAgentBanner: Bool {
        toast.trailingStyle == .checkmarkRing
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                if isDeviceRingBanner {
                    Image(systemName: toast.iconSystemName)
                        .font(.system(size: 24, weight: .medium))
                        .foregroundStyle(.white.opacity(0.94))
                        .frame(width: 38, height: 38)
                } else if isFinishedAgentBanner {
                    let brand = AIProviderBrand.fromIconName(toast.iconSystemName)
                    let badgeFill = brand?.brandColor ?? accentColor
                    ZStack(alignment: .bottomTrailing) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(badgeFill.opacity(0.90))
                            .frame(width: 36, height: 36)
                            .overlay {
                                if let brand {
                                    AIProviderBrandIcon(brand: brand, size: 19, color: .white)
                                } else {
                                    Image(systemName: toast.iconSystemName)
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(.white)
                                }
                            }
                        Circle()
                            .fill(NotchTheme.green)
                            .frame(width: 14, height: 14)
                            .overlay {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 7.5, weight: .black))
                                    .foregroundStyle(.black)
                            }
                            .overlay {
                                Circle().strokeBorder(Color.black, lineWidth: 1.5)
                            }
                            .offset(x: 3, y: 3)
                    }
                    .frame(width: 38, height: 38)
                } else {
                    ZStack {
                        Circle()
                            .fill(accentColor.opacity(0.22))
                        Circle()
                            .strokeBorder(accentColor.opacity(0.35), lineWidth: 0.75)
                        if let brand = AIProviderBrand.fromIconName(toast.iconSystemName) {
                            AIProviderBrandIcon(brand: brand, size: 16, color: brand == .antigravity ? nil : .white)
                        } else {
                            Image(systemName: toast.iconSystemName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(accentColor)
                        }
                    }
                    .frame(width: 36, height: 36)
                }

                VStack(alignment: .leading, spacing: 2) {
                    if toast.subtitleAboveTitle, let subtitle = toast.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(NotchTheme.textSecondary)
                            .lineLimit(1)
                        Text(toast.title)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    } else {
                        Text(toast.title)
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        if let subtitle = toast.subtitle {
                            Text(subtitle)
                                .font(.system(size: 11.5))
                                .foregroundStyle(NotchTheme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                }

                Spacer(minLength: 8)

                switch toast.trailingStyle {
                case let .batteryRing(percent):
                    CircularBatteryRing(percent: percent)
                case .checkmarkRing:
                    ZStack {
                        Circle()
                            .stroke(NotchTheme.green, lineWidth: 2)
                        Image(systemName: "checkmark")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(NotchTheme.green)
                    }
                    .frame(width: 32, height: 32)
                case .chevron:
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white.opacity(isHovering ? 0.85 : 0.40))
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct AgentActivityBadge: View {
    let elapsed: String?
    var brand: AIProviderBrand? = nil

    private var primaryColor: Color {
        brand?.brandColor ?? NotchTheme.purple
    }

    private var secondaryColor: Color {
        brand?.secondaryWaveColor ?? NotchTheme.mint
    }

    var body: some View {
        HStack(spacing: 5) {
            AgentWaveBars(color: primaryColor, secondary: secondaryColor)
            if let elapsed, !elapsed.isEmpty {
                Text(elapsed)
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.92))
                    .monospacedDigit()
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(primaryColor.opacity(0.22), in: Capsule())
        .overlay {
            Capsule().strokeBorder(primaryColor.opacity(0.45), lineWidth: 0.5)
        }
        .fixedSize()
    }
}

private struct AgentWaveBars: View {
    let color: Color
    let secondary: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .center, spacing: 2) {
                ForEach(0..<3, id: \.self) { idx in
                    let phase = t * (4.6 + Double(idx) * 0.9) + Double(idx) * 1.4
                    let h = 4.0 + 6.5 * (0.5 + 0.5 * sin(phase))
                    Capsule()
                        .fill(idx == 1 ? secondary : color)
                        .frame(width: 2.2, height: h)
                }
            }
            .frame(width: 11, height: 11)
        }
        .transaction { $0.animation = nil }
    }
}

private struct AudioEqualizerBars: View {
    let color: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { idx in
                    let phase = t * (4.8 + Double(idx) * 1.1) + Double(idx) * 1.5
                    let h = 4.5 + 8.5 * (0.5 + 0.5 * sin(phase))
                    Capsule()
                        .fill(color)
                        .frame(width: 2.2, height: h)
                }
            }
            .frame(width: 11, height: 14)
        }
        .transaction { $0.animation = nil }
    }
}
