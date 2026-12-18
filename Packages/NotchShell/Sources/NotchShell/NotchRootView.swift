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
    @Namespace private var tabHighlightNamespace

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

    private var targetBodySize: CGSize {
        let settings = viewModel.registry.settings
        if let overlay = viewModel.registry.liveActivities.activeOverlay, viewModel.presentation != .expanded {
            let collapsed = NotchGeometry.collapsedSize(
                metrics: metrics,
                activityCount: viewModel.registry.liveActivities.visibleActivities.count
            )
            let isCompactHUD = overlay.id.hasPrefix("hud-")
            return CGSize(
                width: max(collapsed.width, isCompactHUD ? 360 : 410),
                height: metrics.hardwareNotchHeight + (isCompactHUD ? 48 : 136)
            )
        }
        if viewModel.registry.liveActivities.activeToast != nil && viewModel.presentation != .expanded {
            return CGSize(
                width: max(metrics.hardwareNotchWidth + 190, 390),
                height: metrics.hardwareNotchHeight + 70
            )
        }
        switch viewModel.presentation {
        case .collapsed:
            return NotchGeometry.collapsedSize(
                metrics: metrics,
                activityCount: viewModel.registry.liveActivities.visibleActivities.count
            )
        case .peek:
            return CGSize(
                width: max(metrics.hardwareNotchWidth + 190, 390),
                height: metrics.hardwareNotchHeight + 76
            )
        case .expanded:
            return CGSize(
                width: max(CGFloat(settings.expandedWidth), 840),
                height: CGFloat(settings.expandedHeight)
            )
        }
    }

    private var surfaceFill: LinearGradient {
        if hasDropdownSurface {
            return LinearGradient(
                colors: [
                    NotchTheme.housingTop,
                    NotchTheme.housingTop,
                    NotchTheme.housingBottom
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(colors: [.black, .black], startPoint: .top, endPoint: .bottom)
    }

    public var body: some View {
        let isHardware = metrics.hasHardwareNotch
        let bottomRadius: CGFloat = viewModel.presentation == .expanded ? 26 : (hasDropdownSurface ? 20 : 12)
        let topEarRadius: CGFloat = isHardware ? NotchGeometry.earWidth : 0
        let bodySize = targetBodySize

        Group {
            if isHardware {
                let shape = NotchShape(topCornerRadius: topEarRadius, bottomCornerRadius: bottomRadius)
                notchBodyContent
                    .frame(width: bodySize.width, height: bodySize.height, alignment: .top)
                    .background(surfaceFill, in: shape)
                    .clipShape(shape)
                    .overlay {
                        if hasDropdownSurface {
                            shape.stroke(NotchTheme.housingBorderGradient, lineWidth: 0.75)
                        }
                    }
                    .shadow(
                        color: hasDropdownSurface ? .black.opacity(0.72) : .clear,
                        radius: hasDropdownSurface ? 22 : 0,
                        y: hasDropdownSurface ? 12 : 0
                    )
            } else {
                let pillShape = RoundedRectangle(cornerRadius: bottomRadius, style: .continuous)
                notchBodyContent
                    .frame(width: bodySize.width, height: bodySize.height, alignment: .top)
                    .background(surfaceFill, in: pillShape)
                    .clipShape(pillShape)
                    .overlay {
                        pillShape.strokeBorder(NotchTheme.housingBorderGradient, lineWidth: 0.75)
                    }
                    .shadow(
                        color: .black.opacity(hasDropdownSurface ? 0.65 : 0.35),
                        radius: hasDropdownSurface ? 20 : 8,
                        y: hasDropdownSurface ? 10 : 4
                    )
            }
        }
        .animation(NotchTheme.morphSpring, value: bodySize)
        .animation(NotchTheme.morphSpring, value: viewModel.presentation)
        .animation(NotchTheme.toastSpring, value: viewModel.registry.liveActivities.activeToast?.id)
        .animation(NotchTheme.toastSpring, value: viewModel.registry.liveActivities.activeOverlay?.id)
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
    private func hardwareNotchCollapsedRow(activities: [LiveActivityItem]) -> some View {
        if let primary = activities.first, !hasDropdownSurface {
            let accent = NotchTheme.accent(named: primary.accentColorName)
            let earPad: CGFloat = NotchGeometry.earWidth
            let innerWidth = max(0, targetBodySize.width - (earPad * 2))
            // Strict symmetric wings so SwiftUI HStack NEVER pushes text behind the physical camera notch
            let cameraGap = metrics.hardwareNotchWidth + 14
            let wingWidth = max(0, (innerWidth - cameraGap) / 2.0)

            HStack(spacing: 0) {
                // LEFT WING: strictly clamped left of the physical camera
                HStack(spacing: 6) {
                    if let artData = primary.artworkData, let nsImage = NSImage(data: artData) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 19, height: 19)
                            .clipShape(Circle())
                            .overlay {
                                Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.5)
                            }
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
                .padding(.leading, 8)
                .padding(.trailing, 4)
                .frame(width: wingWidth, alignment: .leading)
                .clipped()

                // CENTER GAP: mathematically locked dead-center over the physical MacBook camera
                Color.clear
                    .frame(width: cameraGap)

                // RIGHT WING: strictly clamped right of the physical camera
                HStack(spacing: 5) {
                    if primary.priority == .media && primary.isAnimated {
                        AudioEqualizerBars(color: NotchTheme.green)
                    } else if let subtitle = primary.subtitle {
                        Text(subtitle)
                            .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                            .foregroundStyle(accent)
                            .lineLimit(1)
                    }

                    ForEach(activities.dropFirst()) { extra in
                        let extraAccent = NotchTheme.accent(named: extra.accentColorName)
                        HStack(spacing: 4) {
                            Image(systemName: extra.iconSystemName)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(extraAccent)
                            if let sub = extra.subtitle ?? Optional(extra.title) {
                                Text(sub)
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(.white.opacity(0.92))
                                    .lineLimit(1)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(Color.white.opacity(0.10), in: Capsule())
                        .overlay {
                            Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 0.5)
                        }
                    }
                }
                .padding(.leading, 4)
                .padding(.trailing, 8)
                .frame(width: wingWidth, alignment: .trailing)
                .clipped()
            }
        } else {
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder
    private func virtualPillCollapsedRow(activities: [LiveActivityItem]) -> some View {
        HStack(spacing: 8) {
            if let primary = activities.first {
                let accent = NotchTheme.accent(named: primary.accentColorName)
                if let artData = primary.artworkData, let nsImage = NSImage(data: artData) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 18, height: 18)
                        .clipShape(Circle())
                } else {
                    Image(systemName: primary.iconSystemName)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(accent)
                }
                Text(primary.title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if primary.priority == .media && primary.isAnimated {
                    AudioEqualizerBars(color: NotchTheme.green)
                }
            } else {
                Circle()
                    .fill(NotchTheme.green)
                    .frame(width: 6, height: 6)
                Text(AppBranding.displayName)
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.84))
            }
        }
        .padding(.horizontal, 14)
    }

    private var expandedContent: some View {
        let earPad: CGFloat = metrics.hasHardwareNotch ? NotchGeometry.earWidth : 0

        return VStack(spacing: 0) {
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

    private var headerTabsRow: some View {
        HStack(spacing: 1.5) {
            headerTabItem(id: "home", title: "Home", icon: "house.fill")
            headerTabItem(id: "ai", title: "AI", icon: "sparkles")

            ForEach(viewModel.registry.tabs, id: \.tabID) { tab in
                headerTabItem(id: tab.tabID, title: tab.tabTitle, icon: tab.tabIcon)
            }
        }
        .padding(3)
    }

    private var splitExpandedHeader: some View {
        let earPad: CGFloat = metrics.hasHardwareNotch ? NotchGeometry.earWidth : 0
        let totalInnerWidth = targetBodySize.width - (earPad * 2) - 28
        // Strict hardware camera no-fly zone: NEVER allow tabs or buttons into the physical camera cutout
        let cameraSafeGap: CGFloat = metrics.hasHardwareNotch ? max(metrics.hardwareNotchWidth + 28, 210) : 16
        let sideWingWidth = max(180, (totalInnerWidth - cameraSafeGap) / 2.0)

        return HStack(spacing: 0) {
            // LEFT OF CAMERA: hugs tabs tightly when they fit, or scrolls inside left wing — NEVER enters camera cutout
            ViewThatFits(in: .horizontal) {
                headerTabsRow
                    .fixedSize(horizontal: true, vertical: true)
                    .background(Color.white.opacity(0.075), in: Capsule())
                    .overlay {
                        Capsule().strokeBorder(NotchTheme.cardBorderGradient, lineWidth: 0.6)
                    }

                ScrollView(.horizontal, showsIndicators: false) {
                    headerTabsRow
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(Color.white.opacity(0.075), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(NotchTheme.cardBorderGradient, lineWidth: 0.6)
                }
                .clipShape(Capsule())
            }
            .frame(width: sideWingWidth, alignment: .leading)

            // CENTER: guaranteed empty no-fly zone over the physical webcam cutout
            Color.clear
                .frame(width: cameraSafeGap, height: 30)

            // RIGHT OF CAMERA: strictly clamped inside right wing
            HStack(spacing: 6) {
                ForEach(viewModel.registry.headerQuickActions) { quick in
                    HeaderCircleButton(
                        icon: quick.iconSystemName,
                        active: quick.isActive,
                        activeTint: NotchTheme.accent(named: quick.activeAccentName),
                        helpText: quick.helpText,
                        action: quick.action
                    )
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
                    icon: "gearshape.fill",
                    active: viewModel.selectedTabID == "settings",
                    activeTint: .white,
                    helpText: "Settings"
                ) {
                    withAnimation(NotchTheme.snappySpring) {
                        viewModel.selectedTabID = (viewModel.selectedTabID == "settings") ? "home" : "settings"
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
        }
        .frame(height: 32)
    }

    private func headerTabItem(id: String, title: String, icon: String) -> some View {
        let isSelected = viewModel.selectedTabID == id
        return Button {
            withAnimation(NotchTheme.snappySpring) {
                viewModel.selectedTabID = id
            }
            onRequestRelayout()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                if isSelected {
                    Text(title)
                        .font(.system(size: 11, weight: .semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .foregroundStyle(isSelected ? .white : .white.opacity(0.62))
            .padding(.horizontal, isSelected ? 9 : 6)
            .frame(height: 24)
            .background {
                if isSelected {
                    Capsule()
                        .fill(Color.white.opacity(0.18))
                        .overlay {
                            Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                        }
                        .matchedGeometryEffect(id: "active-tab-pill", in: tabHighlightNamespace)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
        .help(title)
    }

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

    private var aiSharedTabView: some View {
        ScrollView {
            let sections = viewModel.registry.tabSections(for: .ai)
            if sections.isEmpty {
                Text("Enable AI Usage or Agent Activity in Settings.")
                    .font(.callout)
                    .foregroundStyle(NotchTheme.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 220)
            } else {
                VStack(spacing: 11) {
                    ForEach(sections, id: \.id) { section in
                        BentoCardSurface(minHeight: 0) {
                            section.makeSectionView()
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
}

private struct BentoCardSurface<Content: View>: View {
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
                isHovering ? NotchTheme.cardSurfaceHover : NotchTheme.cardSurface,
                in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
            )
            .overlay {
                RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                    .strokeBorder(NotchTheme.cardBorderGradient, lineWidth: 0.75)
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
                .frame(width: 28, height: 28)
                .background(
                    active
                        ? (activeTint == .white ? Color.white.opacity(0.22) : activeTint.opacity(0.24))
                        : Color.white.opacity(isHovering ? 0.16 : 0.085),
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
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { isHovering = $0 }
    }
}

private struct NotchToastBannerView: View {
    let toast: NotchToast
    let onTap: () -> Void
    @State private var isHovering = false

    private var accentColor: Color {
        NotchTheme.accent(named: toast.accentColorName)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(accentColor.opacity(0.22))
                    Circle()
                        .strokeBorder(accentColor.opacity(0.35), lineWidth: 0.75)
                    Image(systemName: toast.iconSystemName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(accentColor)
                }
                .frame(width: 36, height: 36)

                VStack(alignment: .leading, spacing: 2) {
                    Text(toast.title)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    if let subtitle = toast.subtitle {
                        Text(subtitle)
                            .font(.system(size: 11.5))
                            .foregroundStyle(NotchTheme.textSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(isHovering ? 0.85 : 0.40))
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
    }
}

private struct AudioEqualizerBars: View {
    let color: Color
    @State private var animate = false

    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<4, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1.2)
                    .fill(color)
                    .frame(width: 2.3, height: animate ? heights[idx].high : heights[idx].low)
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
        (3.5, 12.5), (6.5, 14.0), (3.0, 11.0), (5.5, 13.0)
    ]
    private let durations: [Double] = [0.40, 0.54, 0.36, 0.48]
}
