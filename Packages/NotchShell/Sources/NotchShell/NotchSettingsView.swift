import NotchCoreKit
import SwiftUI

struct NotchSettingsView: View {
    @Bindable var registry: ModuleRegistry
    let onRelayout: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                shellSettingsSection
                homeCardsVisibilitySection
                modulesToggleSection

                ForEach(registry.settingsSections, id: \.id) { section in
                    section.makeSettingsView()
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(14)
        }
    }

    private var shellSettingsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Notch Shell & Geometry")
                .font(.headline)
                .foregroundStyle(.white)

            HStack {
                Text("Panel Width: \(Int(registry.settings.expandedWidth))pt")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                Slider(value: Binding(
                    get: { registry.settings.expandedWidth },
                    set: {
                        registry.settings.expandedWidth = $0
                        onRelayout()
                    }
                ), in: 680...960, step: 10)
            }

            HStack {
                Text("Panel Height: \(Int(registry.settings.expandedHeight))pt")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
                Slider(value: Binding(
                    get: { registry.settings.expandedHeight },
                    set: {
                        registry.settings.expandedHeight = $0
                        onRelayout()
                    }
                ), in: 280...560, step: 10)
            }

            Toggle("Hide from Screen Capture", isOn: Binding(
                get: { registry.settings.hideFromScreenCapture },
                set: {
                    registry.settings.hideFromScreenCapture = $0
                    onRelayout()
                }
            ))
            .font(.callout)
            .foregroundStyle(.white.opacity(0.9))

            Toggle("Peek on Hover", isOn: Binding(
                get: { registry.settings.hoverToOpenEnabled },
                set: { registry.settings.hoverToOpenEnabled = $0 }
            ))
            .font(.callout)
            .foregroundStyle(.white.opacity(0.9))
        }
        .padding(12)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var homeCardsVisibilitySection: some View {
        let cardProviders = registry.modules.compactMap { $0 as? any HomeCardProvider }.sorted { $0.defaultCardOrder < $1.defaultCardOrder }
        return VStack(alignment: .leading, spacing: 8) {
            Text("Home Dashboard Cards")
                .font(.headline)
                .foregroundStyle(.white)

            ForEach(cardProviders, id: \.id) { provider in
                HStack {
                    Image(systemName: provider.iconSystemName)
                        .frame(width: 20)
                        .foregroundStyle(.white.opacity(0.75))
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
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var modulesToggleSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Modules")
                .font(.headline)
                .foregroundStyle(.white)

            ForEach(registry.modules, id: \.id) { module in
                HStack {
                    Image(systemName: module.iconSystemName)
                        .frame(width: 20)
                        .foregroundStyle(.white.opacity(0.8))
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
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
