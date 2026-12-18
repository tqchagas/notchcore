import AppKit
import Foundation
import NotchCoreKit
import SwiftTerm
import SwiftUI

@MainActor
public final class TerminalSession: Identifiable {
    public let id: UUID
    public var title: String
    public let terminalView: LocalProcessTerminalView

    public init(title: String = "zsh", fontSize: CGFloat = 12) {
        self.id = UUID()
        self.title = title

        let tv = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))
        tv.configureNativeColors()
        tv.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)

        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color")
        env.append("LANG=en_US.UTF-8")
        tv.startProcess(executable: shell, args: ["-l"], environment: env, execName: nil)

        self.terminalView = tv
    }

    public func terminate() {
        terminalView.terminate()
    }
}

@MainActor
@Observable
public final class TerminalSessionManager {
    public private(set) var sessions: [TerminalSession] = []
    public var selectedSessionID: UUID?
    public var fontSize: CGFloat = 12 {
        didSet {
            for session in sessions {
                session.terminalView.font = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)
            }
        }
    }

    public init() {}

    public func ensureInitialSession() {
        if sessions.isEmpty {
            addSession()
        }
    }

    @discardableResult
    public func addSession() -> TerminalSession {
        let session = TerminalSession(title: "shell \(sessions.count + 1)", fontSize: fontSize)
        sessions.append(session)
        selectedSessionID = session.id
        return session
    }

    public func closeSession(id: UUID) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }) else { return }
        let removed = sessions.remove(at: idx)
        removed.terminate()
        if selectedSessionID == id {
            selectedSessionID = sessions.last?.id
        }
    }

    public func terminateAll() {
        for session in sessions {
            session.terminate()
        }
        sessions.removeAll()
        selectedSessionID = nil
    }
}

@MainActor
@Observable
public final class TerminalModule: NotchTabProvider, SettingsSectionProvider {
    public let id = "terminal"
    public let displayName = "Notch Terminal"
    public let iconSystemName = "apple.terminal"
    public let requiredPermissions: [PermissionKind] = []
    public private(set) var state: ModuleState = .stopped
    public let isEnabledByDefault = true

    public let tabID = "terminal"
    public let tabTitle = "Terminal"
    public let tabIcon = "apple.terminal"
    public let defaultTabOrder = 30
    public let requiresKeyFocus = true
    public let settingsOrder = 40

    public let sessionManager = TerminalSessionManager()

    public init() {}

    public func start() async {
        state = .running
    }

    public func stop() async {
        sessionManager.terminateAll()
        state = .stopped
    }

    public func makeTabView() -> AnyView {
        AnyView(NotchTerminalTabView(manager: sessionManager))
    }

    public func makeSettingsView() -> AnyView {
        AnyView(TerminalSettingsView(manager: sessionManager))
    }
}

private struct TerminalHostView: NSViewRepresentable {
    let terminalView: LocalProcessTerminalView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(in: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if terminalView.superview !== nsView {
            attach(in: nsView)
        }
    }

    private func attach(in container: NSView) {
        terminalView.removeFromSuperview()
        terminalView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(terminalView)
        NSLayoutConstraint.activate([
            terminalView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            terminalView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            terminalView.topAnchor.constraint(equalTo: container.topAnchor),
            terminalView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}

private struct NotchTerminalTabView: View {
    @Bindable var manager: TerminalSessionManager

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach(manager.sessions) { session in
                    let isSelected = manager.selectedSessionID == session.id
                    HStack(spacing: 4) {
                        Text(session.title)
                            .font(.caption.monospaced())
                            .foregroundStyle(isSelected ? .white : .white.opacity(0.65))
                        if manager.sessions.count > 1 {
                            Button {
                                manager.closeSession(id: session.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.55))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(isSelected ? Color.white.opacity(0.16) : Color.white.opacity(0.05), in: Capsule())
                    .onTapGesture {
                        manager.selectedSessionID = session.id
                    }
                }

                Button {
                    manager.addSession()
                } label: {
                    Image(systemName: "plus")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(5)
                        .background(Color.white.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)

                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)

            if let active = manager.sessions.first(where: { $0.id == manager.selectedSessionID }) ?? manager.sessions.first {
                TerminalHostView(terminalView: active.terminalView)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 10)
            }
        }
        .onAppear {
            manager.ensureInitialSession()
        }
    }
}

private struct TerminalSettingsView: View {
    @Bindable var manager: TerminalSessionManager

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            NotchCardHeader("Notch Terminal", icon: "terminal", tint: NotchTheme.cyan)
            HStack(spacing: 12) {
                Text("Font Size")
                    .font(.system(size: 12))
                    .foregroundStyle(NotchTheme.textPrimary)
                NotchCapsuleBar(
                    value: Double(manager.fontSize - 10) / 8.0,
                    tint: NotchTheme.cyan,
                    height: 6
                ) { ratio in
                    manager.fontSize = CGFloat((10.0 + ratio * 8.0).rounded())
                }
                Text("\(Int(manager.fontSize))pt")
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .foregroundStyle(NotchTheme.textSecondary)
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }
}
