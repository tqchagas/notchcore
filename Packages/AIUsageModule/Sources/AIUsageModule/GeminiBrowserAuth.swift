import AppKit
import CryptoKit
import Darwin
import Foundation
import NotchCoreKit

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

/// Parses visible usage text from `https://gemini.google.com/usage` (English & Portuguese).
public enum GeminiUsageTextParser {
    public static func parse(pageText: String, now: Date = Date()) -> GeminiWebQuotaSnapshot? {
        let lower = pageText.lowercased()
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

public struct GeminiOAuthTokens: Codable, Sendable {
    public let accessToken: String
    public let refreshToken: String?
    public let expiresAt: Date
    public let clientID: String
    public let clientSecret: String?
}

/// System-browser authentication & quota helper for Google Gemini (no embedded WebView).
/// Supports RFC 8252 PKCE OAuth in the user's default browser, AI Studio API key, and direct browser usage link.
@MainActor
@Observable
public final class GeminiBrowserAuthManager {
    public static let usageURL = URL(string: "https://gemini.google.com/usage")!
    public static let aiStudioKeyURL = URL(string: "https://aistudio.google.com/apikey")!

    private static let oauthTokensAccount = "ai.gemini.oauthTokens"
    private static let manualTokenAccount = "ai.gemini.token"

    public private(set) var isAuthorizing: Bool = false
    public private(set) var authStatusMessage: String?

    private let keychain: KeychainStore

    public init(keychain: KeychainStore) {
        self.keychain = keychain
    }

    public var hasStoredCredentials: Bool {
        if let raw = try? keychain.getData(account: Self.oauthTokensAccount), !raw.isEmpty {
            return true
        }
        if let tok = try? keychain.getString(account: Self.manualTokenAccount), !tok.isEmpty {
            return true
        }
        return false
    }

    public func openUsageInDefaultBrowser() {
        NSWorkspace.shared.open(Self.usageURL)
    }

    public func openAIStudioInDefaultBrowser() {
        NSWorkspace.shared.open(Self.aiStudioKeyURL)
    }

    public func saveManualCredential(_ value: String) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try keychain.setString(trimmed, account: Self.manualTokenAccount)
        authStatusMessage = "Saved in Keychain."
    }

    public func disconnect() {
        try? keychain.delete(account: Self.oauthTokensAccount)
        try? keychain.delete(account: Self.manualTokenAccount)
        authStatusMessage = "Disconnected."
    }

    /// Runs a standard RFC 8252 PKCE OAuth 2.0 flow in the user's default browser using an ephemeral localhost callback.
    public func authorizeInDefaultBrowser(clientID: String, clientSecret: String? = nil) async -> Bool {
        let cleanClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanClientID.isEmpty else {
            authStatusMessage = "Enter your Google OAuth Client ID first."
            return false
        }

        isAuthorizing = true
        authStatusMessage = "Opening browser for Google sign-in…"
        defer { isAuthorizing = false }

        let verifier = Self.generatePKCEVerifier()
        let challenge = Self.pkceS256Challenge(for: verifier)
        let stateToken = UUID().uuidString

        guard let loopback = LoopbackOAuthServer.start() else {
            authStatusMessage = "Could not bind local OAuth callback port."
            return false
        }

        let redirectURI = "http://127.0.0.1:\(loopback.port)/oauth-callback"
        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: cleanClientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: "https://www.googleapis.com/auth/cloud-platform email profile"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: stateToken)
        ]

        guard let authURL = comps.url else {
            loopback.stop()
            return false
        }

        NotificationCenter.default.post(name: .notchCoreRequestCollapse, object: nil)
        NSWorkspace.shared.open(authURL)

        let callbackResult = await loopback.waitForCode(expectedState: stateToken, timeoutSeconds: 120)
        loopback.stop()

        guard let code = callbackResult else {
            authStatusMessage = "Sign-in cancelled or timed out."
            return false
        }

        guard let tokens = await exchangeCodeForTokens(
            code: code,
            verifier: verifier,
            redirectURI: redirectURI,
            clientID: cleanClientID,
            clientSecret: clientSecret?.trimmingCharacters(in: .whitespacesAndNewlines)
        ) else {
            authStatusMessage = "Token exchange failed. Check Client ID / Secret."
            return false
        }

        if let data = try? JSONEncoder().encode(tokens) {
            try? keychain.setData(data, account: Self.oauthTokensAccount)
            authStatusMessage = "Authorized via browser!"
            return true
        }
        return false
    }

    public func validOAuthAccessToken() async -> String? {
        guard let data = try? keychain.getData(account: Self.oauthTokensAccount),
              let tokens = try? JSONDecoder().decode(GeminiOAuthTokens.self, from: data) else {
            return nil
        }

        if tokens.expiresAt.timeIntervalSinceNow > 90 {
            return tokens.accessToken
        }

        guard let refreshToken = tokens.refreshToken, !refreshToken.isEmpty else {
            return tokens.accessToken
        }

        if let refreshed = await refreshAccessToken(tokens: tokens, refreshToken: refreshToken),
           let encoded = try? JSONEncoder().encode(refreshed) {
            try? keychain.setData(encoded, account: Self.oauthTokensAccount)
            return refreshed.accessToken
        }
        return tokens.accessToken
    }

    private func exchangeCodeForTokens(
        code: String,
        verifier: String,
        redirectURI: String,
        clientID: String,
        clientSecret: String?
    ) async -> GeminiOAuthTokens? {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var items = [
            URLQueryItem(name: "code", value: code),
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "code_verifier", value: verifier),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "grant_type", value: "authorization_code")
        ]
        if let clientSecret, !clientSecret.isEmpty {
            items.append(URLQueryItem(name: "client_secret", value: clientSecret))
        }
        var bodyComps = URLComponents()
        bodyComps.queryItems = items
        req.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            return nil
        }
        let refresh = json["refresh_token"] as? String
        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        return GeminiOAuthTokens(
            accessToken: access,
            refreshToken: refresh,
            expiresAt: Date().addingTimeInterval(expiresIn),
            clientID: clientID,
            clientSecret: clientSecret
        )
    }

    private func refreshAccessToken(tokens: GeminiOAuthTokens, refreshToken: String) async -> GeminiOAuthTokens? {
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else { return nil }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 10
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")

        var items = [
            URLQueryItem(name: "client_id", value: tokens.clientID),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "grant_type", value: "refresh_token")
        ]
        if let secret = tokens.clientSecret, !secret.isEmpty {
            items.append(URLQueryItem(name: "client_secret", value: secret))
        }
        var bodyComps = URLComponents()
        bodyComps.queryItems = items
        req.httpBody = bodyComps.percentEncodedQuery?.data(using: .utf8)

        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else {
            return nil
        }
        let expiresIn = (json["expires_in"] as? Double) ?? 3600
        return GeminiOAuthTokens(
            accessToken: access,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(expiresIn),
            clientID: tokens.clientID,
            clientSecret: tokens.clientSecret
        )
    }

    private static func generatePKCEVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func pkceS256Challenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

private final class LoopbackOAuthServer: @unchecked Sendable {
    let port: UInt16
    private var serverFD: Int32

    private init(port: UInt16, serverFD: Int32) {
        self.port = port
        self.serverFD = serverFD
    }

    static func start() -> LoopbackOAuthServer? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0 // ephemeral port
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 4) == 0 else {
            close(fd)
            return nil
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &boundAddr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                getsockname(fd, sockPtr, &len)
            }
        }
        let port = UInt16(bigEndian: boundAddr.sin_port)
        return LoopbackOAuthServer(port: port, serverFD: fd)
    }

    func waitForCode(expectedState: String, timeoutSeconds: Int) async -> String? {
        let fd = serverFD
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&pfd, 1, Int32(timeoutSeconds * 1000))
                guard ready > 0 else {
                    continuation.resume(returning: nil)
                    return
                }

                var clientAddr = sockaddr_in()
                var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr in
                    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
                        accept(fd, sockPtr, &clientLen)
                    }
                }
                guard clientFD >= 0 else {
                    continuation.resume(returning: nil)
                    return
                }
                defer { close(clientFD) }

                var buf = [UInt8](repeating: 0, count: 4096)
                let count = Darwin.read(clientFD, &buf, buf.count)
                let reqStr = count > 0 ? (String(bytes: buf[0..<count], encoding: .utf8) ?? "") : ""

                var extractedCode: String?
                if let firstLine = reqStr.components(separatedBy: "\r\n").first {
                    let parts = firstLine.split(separator: " ")
                    if parts.count >= 2,
                       let comps = URLComponents(string: "http://127.0.0.1" + String(parts[1])) {
                        let state = comps.queryItems?.first(where: { $0.name == "state" })?.value
                        let code = comps.queryItems?.first(where: { $0.name == "code" })?.value
                        if state == expectedState {
                            extractedCode = code
                        }
                    }
                }

                let html = extractedCode != nil
                    ? "<html><body style='font-family:-apple-system;background:#111;color:#fff;text-align:center;padding:60px'><h2>NotchCore Authorized ✓</h2><p>You can close this tab and return to NotchCore.</p></body></html>"
                    : "<html><body style='font-family:-apple-system;background:#111;color:#fff;text-align:center;padding:60px'><h2>Authorization Cancelled</h2><p>You can close this tab.</p></body></html>"
                let httpResp = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nConnection: close\r\n\r\n\(html)"
                _ = httpResp.withCString { Darwin.write(clientFD, $0, strlen($0)) }

                continuation.resume(returning: extractedCode)
            }
        }
    }

    func stop() {
        if serverFD >= 0 {
            close(serverFD)
            serverFD = -1
        }
    }
}
