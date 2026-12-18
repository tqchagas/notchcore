import NotchCoreKit
import SwiftUI

struct NotchSettingsView: View {
    @Bindable var registry: ModuleRegistry
    let onRelayout: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                shellSettingsSection
                homeCardsVisibilitySection
                modulesToggleSection

                ForEach(registry.settingsSections, id: \.id) { section in
                    section.makeSettingsView()
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(NotchTheme.cardSurface, in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                                .strokeBorder(NotchTheme.cardBorderGradient, lineWidth: 0.75)
                        }
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
        }
        .clipped()
    }

    private var shellSettingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Notch Shell & Geometry", icon: "menubar.dock.rectangle", tint: NotchTheme.blue)

            HStack(spacing: 10) {
                Text("Width: \(Int(registry.settings.expandedWidth))pt")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .frame(width: 96, alignment: .leading)
                NotchCapsuleBar(
                    value: (registry.settings.expandedWidth - 820) / (1080 - 820),
                    tint: NotchTheme.blue,
                    height: 5
                ) { ratio in
                    registry.settings.expandedWidth = (820 + ratio * (1080 - 820)).rounded()
                    onRelayout()
                }
            }

            HStack(spacing: 10) {
                Text("Height: \(Int(registry.settings.expandedHeight))pt")
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .frame(width: 96, alignment: .leading)
                NotchCapsuleBar(
                    value: (registry.settings.expandedHeight - 320) / (580 - 320),
                    tint: NotchTheme.blue,
                    height: 5
                ) { ratio in
                    registry.settings.expandedHeight = (320 + ratio * (580 - 320)).rounded()
                    onRelayout()
                }
            }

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
        }
        .padding(14)
        .background(NotchTheme.cardSurface, in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorderGradient, lineWidth: 0.75)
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
        .background(NotchTheme.cardSurface, in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorderGradient, lineWidth: 0.75)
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
        .background(NotchTheme.cardSurface, in: RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: NotchTheme.cardRadius, style: .continuous)
                .strokeBorder(NotchTheme.cardBorderGradient, lineWidth: 0.75)
        }
    }
}
