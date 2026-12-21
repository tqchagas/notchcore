import AppKit
import NotchCoreKit
import SwiftUI

struct NotchSettingsView: View {
    @Environment(\.notchAppearance) private var appearance
    @Bindable var registry: ModuleRegistry
    let onRelayout: () -> Void
    var onModuleDisabled: ((String) -> Void)? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                startupSection
                lookAndAccentSection
                shellSettingsSection
                homeCardsVisibilitySection
                modulesToggleSection

                ForEach(registry.settingsSections, id: \.id) { section in
                    section.makeSettingsView()
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NotchTheme.cardFill(for: appearance), in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                                .strokeBorder(NotchTheme.cardBorder(for: appearance), lineWidth: 0.75)
                        }
                }

                aboutSection
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .clipped()
        .onAppear {
            registry.launchAtLogin.refresh()
        }
    }

    private var startupSection: some View {
        let accentColor = NotchTheme.accent(for: registry.settings.accentPreset)
        let manager = registry.launchAtLogin
        return VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("System & Startup", icon: "power.circle.fill", tint: accentColor)

            Toggle(isOn: Binding(
                get: { manager.isEnabled },
                set: { manager.setEnabled($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Launch NotchCore at Login")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.95))
                    Text(manager.status.summaryText)
                        .font(.system(size: 10.5))
                        .foregroundStyle(manager.status == .requiresApproval ? NotchTheme.amber : NotchTheme.textSecondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .disabled(!manager.isRunningFromAppBundle)

            if manager.status == .requiresApproval || !manager.isInstalledInApplications {
                HStack(spacing: 8) {
                    if !manager.isInstalledInApplications && manager.isRunningFromAppBundle {
                        Label("Move NotchCore.app to /Applications for reliable Launch at Login.", systemImage: "folder.badge.gearshape")
                            .font(.system(size: 10.5))
                            .foregroundStyle(NotchTheme.amber)
                    }
                    Spacer()
                    if manager.status == .requiresApproval {
                        Button("Open Login Items") {
                            manager.openLoginItemsSettings()
                        }
                        .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.amber, isProminent: true))
                    }
                }
            }

            if let error = manager.lastError {
                Text(error)
                    .font(.system(size: 10.5))
                    .foregroundStyle(NotchTheme.red)
            }
        }
        .padding(14)
        .background(NotchTheme.cardFill(for: appearance), in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorder(for: appearance), lineWidth: 0.75)
        }
    }

    private var lookAndAccentSection: some View {
        let accentColor = NotchTheme.accent(for: registry.settings.accentPreset)
        return VStack(alignment: .leading, spacing: 11) {
            NotchCardHeader("Look & Accent", icon: "paintpalette.fill", tint: accentColor)

            HStack(spacing: 10) {
                ForEach(NotchAppearanceMode.allCases) { mode in
                    let selected = registry.settings.appearanceMode == mode
                    Button {
                        withAnimation(NotchTheme.snappySpring) {
                            registry.settings.appearanceMode = mode
                        }
                    } label: {
                        HStack(spacing: 8) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(mode == .black
                                          ? AnyShapeStyle(Color.black)
                                          : AnyShapeStyle(LinearGradient(colors: [Color(red: 0.16, green: 0.24, blue: 0.45), Color(red: 0.45, green: 0.34, blue: 0.26)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                                    .frame(width: 28, height: 20)
                                    .overlay {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.6)
                                    }
                                Image(systemName: mode == .black ? "moon.fill" : "sparkles")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                            VStack(alignment: .leading, spacing: 1) {
                                Text(mode.displayName)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.white)
                                Text(mode == .black ? "Pure OLED pitch-black" : "Frosted translucent glass")
                                    .font(.system(size: 10))
                                    .foregroundStyle(NotchTheme.textSecondary)
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 14))
                                    .foregroundStyle(accentColor)
                            }
                        }
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(
                            selected ? accentColor.opacity(0.14) : Color.white.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(selected ? accentColor.opacity(0.5) : Color.white.opacity(0.08), lineWidth: 0.75)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 10) {
                Text("Accent")
                    .font(.system(size: 11.5))
                    .foregroundStyle(NotchTheme.textSecondary)
                Spacer()
                ForEach(NotchAccentPreset.allCases) { preset in
                    let color = NotchTheme.accent(for: preset)
                    let selected = registry.settings.accentPreset == preset
                    Button {
                        withAnimation(NotchTheme.snappySpring) {
                            registry.settings.accentPreset = preset
                        }
                    } label: {
                        Circle()
                            .fill(color)
                            .frame(width: 18, height: 18)
                            .overlay {
                                if selected {
                                    Circle()
                                        .strokeBorder(Color.white, lineWidth: 2)
                                        .padding(-3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .help(preset.displayName)
                }
            }
        }
        .padding(14)
        .background(NotchTheme.cardFill(for: appearance), in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorder(for: appearance), lineWidth: 0.75)
        }
    }

    private var shellSettingsSection: some View {
        let accentColor = NotchTheme.accent(for: registry.settings.accentPreset)
        let displays = NotchGeometry.availableDisplays()
        let selectedScreen = NotchGeometry.resolveScreen(targetDisplayID: registry.settings.targetDisplayID)
        let selectedHasNotch = selectedScreen.map {
            NotchGeometry.metrics(for: $0, settings: registry.settings).hasHardwareNotch
        } ?? true

        return VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Notch Shell & Geometry", icon: "menubar.dock.rectangle", tint: accentColor)

            if displays.count > 1 {
                HStack(spacing: 10) {
                    Text("Display")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Picker("", selection: Binding(
                        get: { registry.settings.targetDisplayID },
                        set: {
                            registry.settings.targetDisplayID = $0
                            onRelayout()
                        }
                    )) {
                        Text("Auto (Built-in Notch)").tag(UInt32(0))
                        ForEach(displays) { display in
                            Text(display.hasHardwareNotch ? "\(display.name) (Notch)" : display.name)
                                .tag(display.id)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 10) {
                Text("Width: \(Int(registry.settings.expandedWidth))pt")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .frame(width: 96, alignment: .leading)
                NotchCapsuleBar(
                    value: (registry.settings.expandedWidth - 840) / (1080 - 840),
                    tint: accentColor,
                    height: 5
                ) { ratio in
                    registry.settings.expandedWidth = (840 + ratio * (1080 - 840)).rounded()
                    onRelayout()
                }
            }

            HStack(spacing: 10) {
                Text("Height: \(Int(registry.settings.expandedHeight))pt")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .frame(width: 96, alignment: .leading)
                NotchCapsuleBar(
                    value: (registry.settings.expandedHeight - 360) / (560 - 360),
                    tint: accentColor,
                    height: 5
                ) { ratio in
                    registry.settings.expandedHeight = (360 + ratio * (560 - 360)).rounded()
                    onRelayout()
                }
            }

            if !selectedHasNotch {
                HStack(spacing: 10) {
                    Text("Pill: \(Int(registry.settings.virtualPillWidth))pt")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(NotchTheme.textSecondary)
                        .frame(width: 96, alignment: .leading)
                    NotchCapsuleBar(
                        value: (registry.settings.virtualPillWidth - 160) / (320 - 160),
                        tint: accentColor,
                        height: 5
                    ) { ratio in
                        registry.settings.virtualPillWidth = (160 + ratio * (320 - 160)).rounded()
                        onRelayout()
                    }
                }

                HStack(spacing: 10) {
                    Text("Offset: \(Int(registry.settings.virtualPillVerticalOffset))pt")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(NotchTheme.textSecondary)
                        .frame(width: 96, alignment: .leading)
                    NotchCapsuleBar(
                        value: registry.settings.virtualPillVerticalOffset / 24.0,
                        tint: accentColor,
                        height: 5
                    ) { ratio in
                        registry.settings.virtualPillVerticalOffset = (ratio * 24.0).rounded()
                        onRelayout()
                    }
                }
            }

            Toggle(isOn: Binding(
                get: { registry.settings.hideInFullscreen },
                set: {
                    registry.settings.hideInFullscreen = $0
                    onRelayout()
                }
            )) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Hide Notch in Full-Screen Video")
                        .font(.callout)
                        .foregroundStyle(.white.opacity(0.9))
                    Text("Auto-hides on fullscreen YouTube, media players & games while staying visible in regular app Spaces.")
                        .font(.system(size: 10))
                        .foregroundStyle(NotchTheme.textSecondary)
                }
            }
            .toggleStyle(.switch)
            .controlSize(.small)

            Toggle("Hide from Screen Capture", isOn: Binding(
                get: { registry.settings.hideFromScreenCapture },
                set: {
                    registry.settings.hideFromScreenCapture = $0
                    onRelayout()
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.callout)
            .foregroundStyle(.white.opacity(0.9))

            Toggle("Peek on Hover", isOn: Binding(
                get: { registry.settings.hoverToOpenEnabled },
                set: { registry.settings.hoverToOpenEnabled = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.callout)
            .foregroundStyle(.white.opacity(0.9))

            Toggle("Auto-Collapse on Outside Click", isOn: Binding(
                get: { registry.settings.autoCollapseOnOutsideClick },
                set: { registry.settings.autoCollapseOnOutsideClick = $0 }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
            .font(.callout)
            .foregroundStyle(.white.opacity(0.9))
        }
        .padding(14)
        .background(NotchTheme.cardFill(for: appearance), in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorder(for: appearance), lineWidth: 0.75)
        }
    }

    private var homeCardsVisibilitySection: some View {
        let cardProviders = registry.modules.compactMap { $0 as? any HomeCardProvider }.sorted { $0.defaultCardOrder < $1.defaultCardOrder }
        return VStack(alignment: .leading, spacing: 8) {
            NotchCardHeader("Home Dashboard Cards", icon: "square.grid.2x2", tint: NotchTheme.purple)

            ForEach(cardProviders, id: \.id) { provider in
                HStack {
                    Image(systemName: provider.iconSystemName)
                        .frame(width: 20)
                        .foregroundStyle(NotchTheme.textSecondary)
                    Text(provider.displayName)
                        .font(.callout)
                        .foregroundStyle(.white)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { !registry.settings.hiddenHomeCards.contains(provider.id) },
                        set: { visible in
                            if visible {
                                registry.settings.hiddenHomeCards.remove(provider.id)
                            } else {
                                registry.settings.hiddenHomeCards.insert(provider.id)
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            }
        }
        .padding(14)
        .background(NotchTheme.cardFill(for: appearance), in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorder(for: appearance), lineWidth: 0.75)
        }
    }

    private var modulesToggleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            NotchCardHeader("Modules", icon: "puzzlepiece.extension", tint: NotchTheme.green)

            ForEach(registry.modules, id: \.id) { module in
                HStack {
                    Image(systemName: module.iconSystemName)
                        .frame(width: 20)
                        .foregroundStyle(NotchTheme.textSecondary)
                    Text(module.displayName)
                        .font(.callout)
                        .foregroundStyle(.white)
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { registry.settings.isModuleEnabled(module.id, defaultValue: module.isEnabledByDefault) },
                        set: { enabled in
                            Task {
                                await registry.setModuleEnabled(module.id, enabled: enabled)
                                if !enabled, let tab = module as? any NotchTabProvider {
                                    onModuleDisabled?(tab.tabID)
                                }
                                onRelayout()
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                }
            }
        }
        .padding(14)
        .background(NotchTheme.cardFill(for: appearance), in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorder(for: appearance), lineWidth: 0.75)
        }
    }

    private var aboutSection: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(AppBranding.displayName) \(AppBranding.versionDisplayString)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white)
                Text(Bundle.main.bundleURL.standardizedFileURL.path)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(NotchTheme.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            Button("GitHub Releases") {
                NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
                NSWorkspace.shared.open(AppBranding.githubReleasesURL)
            }
            .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.accent(for: registry.settings.accentPreset)))
        }
        .padding(14)
        .background(NotchTheme.cardFill(for: appearance), in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorder(for: appearance), lineWidth: 0.75)
        }
    }
}
