import AppKit
import Foundation
import WebKit

public struct GeminiWebQuotaSnapshot: Equatable, Sendable {
    public let primaryUsedRatio: Double
    public let primaryLabel: String
    public let primaryResetText: String?
    public let secondaryUsedRatio: Double?
    public let secondaryLabel: String?
    public let secondaryResetText: String?
    public let planBadge: String?
    public let fetchedAt: Date

    public init(
        primaryUsedRatio: Double,
        primaryLabel: String,
        primaryResetText: String? = nil,
        secondaryUsedRatio: Double? = nil,
        secondaryLabel: String? = nil,
        secondaryResetText: String? = nil,
        planBadge: String? = nil,
        fetchedAt: Date = Date()
    ) {
        self.primaryUsedRatio = min(1.0, max(0.0, primaryUsedRatio))
        self.primaryLabel = primaryLabel
        self.primaryResetText = primaryResetText
        self.secondaryUsedRatio = secondaryUsedRatio.map { min(1.0, max(0.0, $0)) }
        self.secondaryLabel = secondaryLabel
        self.secondaryResetText = secondaryResetText
        self.planBadge = planBadge
        self.fetchedAt = fetchedAt
    }
}

/// Parses visible usage text rendered on `https://gemini.google.com/usage` (English & Portuguese).
public enum GeminiUsageTextParser {
    public static func parse(pageText: String, now: Date = Date()) -> GeminiWebQuotaSnapshot? {
        let lower = pageText.lowercased()
        // Detect unauthenticated Google sign-in redirect
        if lower.contains("accounts.google.com") || lower.contains("sign in to continue") || lower.contains("fazer login") {
            return nil
        }

        let planBadge: String? = {
            if lower.contains("ai ultra") || lower.contains("ultra") { return "AI Ultra" }
            if lower.contains("ai pro") || lower.contains("advanced") { return "AI Pro" }
            if lower.contains("ai plus") { return "AI Plus" }
            if lower.contains("workspace") || lower.contains("business") { return "Workspace" }
            return nil
        }()

        // Extract percentage mentions like "42% used", "58% remaining", "42% usado", "58% restante"
        let lines = pageText
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        struct ExtractedMeter {
            let usedRatio: Double
            let label: String
            let reset: String?
        }

        var meters: [ExtractedMeter] = []
        let pctRegex = try? NSRegularExpression(pattern: "(\\d{1,3})\\s*%", options: [])

        for (idx, line) in lines.enumerated() {
            let nsLine = line as NSString
            guard let match = pctRegex?.firstMatch(in: line, range: NSRange(location: 0, length: nsLine.length)),
                  let pctVal = Double(nsLine.substring(with: match.range(at: 1))),
                  pctVal >= 0 && pctVal <= 100 else {
                continue
            }

            let prevLine = idx > 0 ? lines[idx - 1] : ""
            let nextLine = idx + 1 < lines.count ? lines[idx + 1] : ""
            let labelContext = [prevLine, line].joined(separator: " ").lowercased()
            let resetContext = [line, nextLine].joined(separator: " ").lowercased()

            let isRemaining = line.lowercased().contains("remaining")
                || line.lowercased().contains("left")
                || line.lowercased().contains("restante")
                || line.lowercased().contains("disponível")
            let usedRatio = isRemaining ? (100.0 - pctVal) / 100.0 : pctVal / 100.0

            let label: String
            if labelContext.contains("5-hour") || labelContext.contains("5 hour") || labelContext.contains("5h") || labelContext.contains("session") {
                label = "5h window"
            } else if labelContext.contains("week") || labelContext.contains("7 day") || labelContext.contains("seman") {
                label = "Weekly quota"
            } else if labelContext.contains("flash") {
                label = "Flash quota"
            } else if labelContext.contains("pro") || labelContext.contains("neon") || labelContext.contains("deep") {
                label = "Pro quota"
            } else {
                label = meters.isEmpty ? "Primary quota" : "Secondary quota"
            }

            let reset = extractResetHint(from: resetContext)
            meters.append(ExtractedMeter(usedRatio: usedRatio, label: label, reset: reset))
        }

        guard let first = meters.first else { return nil }
        let second = meters.count > 1 ? meters[1] : nil
        return GeminiWebQuotaSnapshot(
            primaryUsedRatio: first.usedRatio,
            primaryLabel: first.label,
            primaryResetText: first.reset,
            secondaryUsedRatio: second?.usedRatio,
            secondaryLabel: second?.label,
            secondaryResetText: second?.reset,
            planBadge: planBadge,
            fetchedAt: now
        )
    }

    private static func extractResetHint(from text: String) -> String? {
        // Matches patterns like "resets in 2h 15m", "in 45m", "redefine em 3h"
        let pattern = "(?:resets?|redefine|renov[ae])[^\\n]{0,20}?(\\d+\\s*[dh]\\s*(?:\\d+\\s*[hm])?|\\d+\\s*m(?:in)?|\\d{1,2}:\\d{2}\\s*(?:am|pm)?)"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else {
            return nil
        }
        return ns.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
public final class GeminiWebSessionManager: NSObject, WKNavigationDelegate {
    public static let usageURL = URL(string: "https://gemini.google.com/usage")!

    public private(set) var isConnected: Bool = UserDefaults.standard.bool(forKey: "notchcore.gemini.webConnected")
    public private(set) var latestSnapshot: GeminiWebQuotaSnapshot?

    private var signInWindow: NSWindow?
    private var signInWebView: WKWebView?
    private var onSignInUpdated: ((GeminiWebQuotaSnapshot?) -> Void)?

    private var hiddenWebView: WKWebView?
    private var backgroundContinuation: CheckedContinuation<GeminiWebQuotaSnapshot?, Never>?
    private var backgroundTimeoutTask: Task<Void, Never>?

    public override init() {
        super.init()
    }

    public func openSignInWindow(onUpdated: @escaping (GeminiWebQuotaSnapshot?) -> Void) {
        self.onSignInUpdated = onUpdated

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 540, height: 680), configuration: config)
        webView.navigationDelegate = self
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        self.signInWebView = webView

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 540, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = "Sign in to Google Gemini Usage"
        win.contentView = webView
        win.center()
        win.isReleasedWhenClosed = false
        self.signInWindow = win

        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        webView.load(URLRequest(url: Self.usageURL))
    }

    public func signOut() async {
        let store = WKWebsiteDataStore.default()
        let records = await store.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes())
        let googleRecords = records.filter {
            $0.displayName.lowercased().contains("google") || $0.displayName.lowercased().contains("gemini")
        }
        await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: googleRecords)
        isConnected = false
        latestSnapshot = nil
        UserDefaults.standard.set(false, forKey: "notchcore.gemini.webConnected")
    }

    public func fetchUsageInBackground() async -> GeminiWebQuotaSnapshot? {
        guard isConnected else { return nil }
        if backgroundContinuation != nil { return latestSnapshot }

        return await withCheckedContinuation { continuation in
            self.backgroundContinuation = continuation

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .default()
            let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
            webView.navigationDelegate = self
            webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            self.hiddenWebView = webView
            webView.load(URLRequest(url: Self.usageURL))

            self.backgroundTimeoutTask?.cancel()
            self.backgroundTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(9))
                guard !Task.isCancelled else { return }
                self?.finishBackgroundFetch(with: self?.latestSnapshot)
            }
        }
    }

    public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let host = webView.url?.host?.lowercased(), host.contains("gemini.google.com") else {
            return
        }

        // Wait briefly for SPA hydration before reading innerText
        Task { @MainActor [weak self, weak webView] in
            try? await Task.sleep(for: .milliseconds(1600))
            guard let self, let webView else { return }
            let js = "document.body ? document.body.innerText : ''"
            if let text = try? await webView.evaluateJavaScript(js) as? String {
                let parsed = GeminiUsageTextParser.parse(pageText: text)
                if webView === self.signInWebView {
                    self.isConnected = true
                    UserDefaults.standard.set(true, forKey: "notchcore.gemini.webConnected")
                    if let parsed {
                        self.latestSnapshot = parsed
                        self.onSignInUpdated?(parsed)
                        self.signInWindow?.close()
                        self.signInWebView = nil
                    } else {
                        self.onSignInUpdated?(nil)
                    }
                } else if webView === self.hiddenWebView {
                    if let parsed {
                        self.latestSnapshot = parsed
                    }
                    self.finishBackgroundFetch(with: parsed ?? self.latestSnapshot)
                }
            } else if webView === self.hiddenWebView {
                self.finishBackgroundFetch(with: self.latestSnapshot)
            }
        }
    }

    public func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        if webView === hiddenWebView {
            finishBackgroundFetch(with: latestSnapshot)
        }
    }

    private func finishBackgroundFetch(with snapshot: GeminiWebQuotaSnapshot?) {
        backgroundTimeoutTask?.cancel()
        backgroundTimeoutTask = nil
        hiddenWebView?.stopLoading()
        hiddenWebView = nil
        if let cont = backgroundContinuation {
            backgroundContinuation = nil
            cont.resume(returning: snapshot)
        }
    }
}
