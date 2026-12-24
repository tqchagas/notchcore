import AppKit
import Foundation
import NotchCoreKit
import SwiftUI

private enum AgentWorkspaceMode {
    case progress
    case history
}

/// Redesigned Progress + History Agents workspace matching Reference Img 3.
struct AgentProgressWorkspaceView: View {
    @Bindable var module: AgentActivityModule
    @State private var mode: AgentWorkspaceMode = .progress
    @State private var antigravityHooksInstalled = false
    @State private var hookInstallError: String?

    private var hooksURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".gemini/config/hooks.json")
    }

    private var hookBinaryPath: String? {
        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/notchcore-hook").path
        return FileManager.default.isExecutableFile(atPath: bundled) ? bundled : nil
    }

    private var selectedSession: AgentSession? {
        if let id = module.selectedSessionID, let match = module.sessions.first(where: { $0.id == id }) {
            return match
        }
        return module.sessions.first(where: { $0.status == .running || $0.status == .waitingApproval })
            ?? module.sessions.first
    }

    private func brandColor(for source: String) -> Color {
        switch source.lowercased() {
        case "claude": return Color(red: 0.85, green: 0.52, blue: 0.34)
        case "antigravity": return NotchTheme.purple
        case "codex": return NotchTheme.mint
        default: return NotchTheme.amber
        }
    }

    private func dotColor(_ status: AgentSessionStatus) -> Color {
        switch status {
        case .waitingApproval, .waitingForUser: return NotchTheme.amber
        case .running: return NotchTheme.mint
        case .finished: return Color.white.opacity(0.32)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !antigravityHooksInstalled {
                hookInstallBanner
            }

            VStack(alignment: .leading, spacing: 12) {
                // TOP HEADER BAR (matching Img 3: "Progress" on left, green checklist + clock toggles on right)
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: mode == .progress ? "checklist" : "clock.arrow.circlepath")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                        Text(mode == .progress ? "Progress" : "Sessions")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.65))
                    }

                    if mode == .progress && module.sessions.count > 1 {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(module.sessions.prefix(4)) { session in
                                    let active = selectedSession?.id == session.id
                                    Button {
                                        module.selectedSessionID = session.id
                                        module.markSessionRead(session.id)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Circle()
                                                .fill(dotColor(session.status))
                                                .frame(width: 5.5, height: 5.5)
                                            Text(session.projectName)
                                                .font(.system(size: 10.5, weight: active ? .semibold : .medium))
                                                .lineLimit(1)
                                        }
                                        .foregroundStyle(active ? .white : .white.opacity(0.55))
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(
                                            active ? Color.white.opacity(0.13) : Color.white.opacity(0.05),
                                            in: Capsule()
                                        )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }

                    Spacer()

                    HStack(spacing: 6) {
                        Button {
                            withAnimation(NotchTheme.snappySpring) { mode = .progress }
                        } label: {
                            Image(systemName: "checklist")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(mode == .progress ? NotchTheme.green : .white.opacity(0.60))
                                .frame(width: 26, height: 26)
                                .background(
                                    mode == .progress ? NotchTheme.green.opacity(0.22) : Color.white.opacity(0.08),
                                    in: Circle()
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Live Progress view")

                        Button {
                            withAnimation(NotchTheme.snappySpring) { mode = .history }
                        } label: {
                            Image(systemName: "clock")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(mode == .history ? .white : .white.opacity(0.60))
                                .frame(width: 26, height: 26)
                                .background(
                                    mode == .history ? Color.white.opacity(0.18) : Color.white.opacity(0.08),
                                    in: Circle()
                                )
                        }
                        .buttonStyle(.plain)
                        .help("All Sessions history")
                    }
                }

                if mode == .progress {
                    progressModeBody
                } else {
                    historyModeBody
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 196, alignment: .topLeading)
            .background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.09), lineWidth: 0.6)
            }
        }
        .onAppear {
            antigravityHooksInstalled = HookConfigInstaller.isAntigravityInstalled(hooksURL: hooksURL)
        }
    }

    // MARK: - Progress Mode (Img 3 Two-Column Live Checklist + Command Card)

    @ViewBuilder
    private var progressModeBody: some View {
        if let session = selectedSession {
            let accent = brandColor(for: session.source)
            let activeStep = session.steps.last(where: { $0.state == .running }) ?? session.steps.last
            let approval = session.pendingApproval
                ?? (module.pendingApproval?.source == session.source ? module.pendingApproval : nil)

            VStack(alignment: .leading, spacing: 12) {
                // Provider + Task title row: "✦ Claude • Battery live activity"
                HStack(spacing: 8) {
                    Group {
                        if let brand = AIProviderBrand.from(source: session.source) {
                            AIProviderBrandIcon(brand: brand, size: 14, color: brand == .antigravity ? nil : accent)
                        } else {
                            Image(systemName: AgentActivityModule.providerIcon(session.source))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(accent)
                        }
                    }
                    .frame(width: 22, height: 22)
                    .background(accent.opacity(0.18), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

                    Text(AgentActivityModule.shortBrandName(session.source))
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(.white)

                    Text("•")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(accent.opacity(0.85))

                    Text(session.title.isEmpty ? session.projectName : session.title)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(accent)
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    if let model = session.modelName {
                        Text(model)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.65))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }

                // Two-column body: Left checklist, Right live command / approval card
                HStack(alignment: .top, spacing: 16) {
                    // LEFT COLUMN: Step Checklist
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 8) {
                            if session.steps.isEmpty {
                                Text(session.status.label)
                                    .font(.system(size: 12))
                                    .foregroundStyle(NotchTheme.textSecondary)
                            } else {
                                ForEach(session.steps.suffix(6)) { step in
                                    HStack(spacing: 8) {
                                        if step.state == .done {
                                            Image(systemName: "checkmark")
                                                .font(.system(size: 10.5, weight: .bold))
                                                .foregroundStyle(accent.opacity(0.82))
                                                .frame(width: 14)
                                        } else if step.state == .failed {
                                            Image(systemName: "xmark")
                                                .font(.system(size: 10.5, weight: .bold))
                                                .foregroundStyle(NotchTheme.red)
                                                .frame(width: 14)
                                        } else {
                                            Image(systemName: "play.fill")
                                                .font(.system(size: 8.5, weight: .bold))
                                                .foregroundStyle(accent)
                                                .frame(width: 14)
                                        }

                                        Text(stepLabel(step))
                                            .font(.system(size: 12.5, weight: step.state == .running ? .semibold : .regular))
                                            .foregroundStyle(step.state == .running ? .white : .white.opacity(0.56))
                                            .lineLimit(1)
                                            .truncationMode(.tail)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)

                    // RIGHT COLUMN: Live Command Card or Inline Approval Card
                    if let approval {
                        inlineApprovalCard(approval: approval, accent: accent)
                            .frame(width: 295)
                    } else if let step = activeStep {
                        LiveCommandProgressCard(
                            step: step,
                            sessionStatus: session.status,
                            accent: accent,
                            turnCostUSD: session.turnCostUSD
                        )
                        .frame(width: 295)
                    }
                }
            }
        } else {
            emptySessionsState
        }
    }

    private func inlineApprovalCard(approval: PendingAgentApproval, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "hand.raised.fill")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(NotchTheme.amber)
                Text("Permission Required")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
            }

            Text(approval.detail)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(accent)
                .lineLimit(2)

            HStack(spacing: 8) {
                if approval.source == "codex" {
                    Button("In Codex") {
                        Task { await module.deferApprovalToClient(id: approval.id) }
                    }
                    .buttonStyle(NotchPillButtonStyle())
                }
                Spacer(minLength: 2)
                Button("Deny") {
                    Task { await module.respondToApproval(id: approval.id, allow: false) }
                }
                .buttonStyle(NotchPillButtonStyle())

                Button("Allow") {
                    Task { await module.respondToApproval(id: approval.id, allow: true) }
                }
                .buttonStyle(NotchPillButtonStyle(tint: accent, isProminent: true))
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(accent.opacity(0.32), lineWidth: 0.75)
        }
    }

    // MARK: - History Mode (Master-Detail All Sessions)

    private var historyModeBody: some View {
        HStack(spacing: 12) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 5) {
                    if module.sessions.isEmpty {
                        Text("No active agent sessions yet.")
                            .font(.system(size: 11))
                            .foregroundStyle(NotchTheme.textSecondary)
                            .padding(12)
                    } else {
                        ForEach(module.sessions) { session in
                            let isSelected = selectedSession?.id == session.id
                            Button {
                                module.selectedSessionID = session.id
                                module.markSessionRead(session.id)
                            } label: {
                                HStack(spacing: 9) {
                                    Group {
                                        if let brand = AIProviderBrand.from(source: session.source) {
                                            AIProviderBrandIcon(brand: brand, size: 13, color: brand == .antigravity ? nil : brandColor(for: session.source))
                                        } else {
                                            Image(systemName: AgentActivityModule.providerIcon(session.source))
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(brandColor(for: session.source))
                                        }
                                    }
                                    .frame(width: 24, height: 24)
                                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(session.projectName)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .lineLimit(1)
                                        Text(session.steps.last?.detail ?? session.status.label)
                                            .font(.system(size: 10.5))
                                            .foregroundStyle(NotchTheme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 4)
                                    Circle()
                                        .fill(dotColor(session.status))
                                        .frame(width: 7, height: 7)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .background(
                                    isSelected ? Color.white.opacity(0.11) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .frame(width: 215)

            VStack(alignment: .leading, spacing: 8) {
                if let session = selectedSession {
                    Text(session.title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text("\(AgentActivityModule.providerLabel(session.source)) · \(session.projectName)")
                        .font(.system(size: 11))
                        .foregroundStyle(NotchTheme.textSecondary)

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(session.steps.suffix(8)) { step in
                                HStack(spacing: 8) {
                                    Image(systemName: step.state == .done ? "checkmark" : (step.state == .failed ? "xmark" : "chevron.right"))
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(step.state == .done ? NotchTheme.textSecondary : (step.state == .failed ? NotchTheme.red : .white))
                                        .frame(width: 12)
                                    Text(stepLabel(step))
                                        .font(.system(size: 11.5, design: step.state == .running ? .monospaced : .default))
                                        .foregroundStyle(step.state == .running ? .white : NotchTheme.textSecondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(step.timestamp, style: .relative)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(NotchTheme.textTertiary)
                                }
                            }
                        }
                    }
                } else {
                    emptySessionsState
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(minHeight: 150)
    }

    // MARK: - Helpers

    private var hookInstallBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkle")
                .foregroundStyle(NotchTheme.purple)
            Text("Connect Antigravity hooks (~/.gemini/config/hooks.json) for live tool tracking & Allow/Deny in the notch.")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
            Spacer()
            Button("Connect Antigravity") {
                guard let bin = hookBinaryPath else {
                    hookInstallError = "Bundled notchcore-hook helper not found in app bundle."
                    return
                }
                do {
                    try HookConfigInstaller.installAntigravityHooks(hooksURL: hooksURL, hookBinaryPath: bin)
                    antigravityHooksInstalled = HookConfigInstaller.isAntigravityInstalled(hooksURL: hooksURL)
                    hookInstallError = nil
                } catch {
                    hookInstallError = error.localizedDescription
                }
            }
            .buttonStyle(NotchPillButtonStyle(tint: NotchTheme.mint, isProminent: true))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(NotchTheme.purple.opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(NotchTheme.purple.opacity(0.35), lineWidth: 0.6)
        }
    }

    private var emptySessionsState: some View {
        VStack(spacing: 6) {
            Spacer()
            Image(systemName: "sparkles")
                .font(.system(size: 22))
                .foregroundStyle(NotchTheme.purple.opacity(0.7))
            Text("Waiting for Antigravity, Claude Code, or Codex")
                .font(.system(size: 12))
                .foregroundStyle(NotchTheme.textSecondary)
            Spacer()
        }
        .frame(maxWidth: .infinity, minHeight: 130)
    }

    private func stepLabel(_ step: AgentSessionStep) -> String {
        let detail = step.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty || detail.caseInsensitiveCompare(step.toolName) == .orderedSame {
            return step.toolName
        }
        let lower = step.toolName.lowercased()
        if lower == "bash" || lower == "run_command" || lower == "shell" || lower == "exec_command" {
            return "Run \(detail)"
        }
        return "\(step.toolName) \(detail)"
    }
}

private struct LiveCommandProgressCard: View {
    let step: AgentSessionStep
    let sessionStatus: AgentSessionStatus
    let accent: Color
    let turnCostUSD: Double

    @State private var barPhase: CGFloat = 0

    private var isRunning: Bool {
        step.state == .running && sessionStatus == .running
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "terminal.fill")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(accent)
                Text(step.detail.isEmpty ? step.toolName : step.detail)
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(accent)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            if isRunning {
                TimelineView(.periodic(from: .now, by: 0.1)) { context in
                    let elapsed = max(0, context.date.timeIntervalSince(step.timestamp))
                    Text(String(format: "%.2f seconds", elapsed))
                        .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.white.opacity(0.55))
                }
            } else {
                HStack(spacing: 6) {
                    Text(sessionStatus == .finished ? "Completed" : step.state.rawValue.capitalized)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.55))
                    if turnCostUSD > 0 {
                        Text(String(format: "· $%.4f", turnCostUSD))
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.42))
                    }
                }
            }

            // Animated slim orange progress bar (matching Img 3)
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let segmentWidth = max(28, width * 0.24)
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(accent.opacity(0.22))
                    if isRunning {
                        Capsule()
                            .fill(accent)
                            .frame(width: segmentWidth)
                            .offset(x: barPhase * (width - segmentWidth))
                    } else {
                        Capsule()
                            .fill(step.state == .failed ? NotchTheme.red : NotchTheme.green.opacity(0.75))
                            .frame(width: width)
                    }
                }
            }
            .frame(height: 3.5)
            .onAppear {
                guard isRunning else { return }
                withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) {
                    barPhase = 1.0
                }
            }
            .onChange(of: isRunning) { _, running in
                if running {
                    barPhase = 0
                    withAnimation(.easeInOut(duration: 1.25).repeatForever(autoreverses: true)) {
                        barPhase = 1.0
                    }
                } else {
                    barPhase = 0
                }
            }
        }
        .padding(12)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.white.opacity(0.11), lineWidth: 0.7)
        }
    }
}
