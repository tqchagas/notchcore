import Foundation

public enum ClipboardSmartAction: Equatable, Sendable {
    case url(URL)
    case colorHex(String)
    case email(String)
    case longText(chars: Int, words: Int)

    public var label: String {
        switch self {
        case .url: return "Open Link"
        case .colorHex(let hex): return hex
        case .email: return "Compose"
        case .longText(let chars, let words): return "\(words)w • \(chars)c"
        }
    }

    public var iconSystemName: String {
        switch self {
        case .url: return "safari"
        case .colorHex: return "eyedropper"
        case .email: return "envelope"
        case .longText: return "text.alignleft"
        }
    }
}

public enum SmartActionDetector {
    public static func detect(in text: String) -> [ClipboardSmartAction] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        var actions: [ClipboardSmartAction] = []

        if let url = detectURL(trimmed) {
            actions.append(.url(url))
        }
        if let hex = detectColorHex(trimmed) {
            actions.append(.colorHex(hex))
        }
        if let email = detectEmail(trimmed) {
            actions.append(.email(email))
        }
        if trimmed.count > 100 {
            let words = trimmed.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
            actions.append(.longText(chars: trimmed.count, words: words))
        }

        return actions
    }

    private static func detectURL(_ text: String) -> URL? {
        guard !text.contains("\n"), !text.contains(" "),
              let url = URL(string: text),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              url.host != nil else {
            return nil
        }
        return url
    }

    private static func detectColorHex(_ text: String) -> String? {
        let pattern = "^#([A-Fa-f0-9]{6}|[A-Fa-f0-9]{8}|[A-Fa-f0-9]{3})$"
        guard text.range(of: pattern, options: .regularExpression) != nil else {
            return nil
        }
        return text.uppercased()
    }

    private static func detectEmail(_ text: String) -> String? {
        let pattern = "^[A-Z0-9a-z._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,}$"
        guard text.range(of: pattern, options: .regularExpression) != nil else {
            return nil
        }
        return text
    }
}
