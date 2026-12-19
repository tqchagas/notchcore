import Foundation

public struct MathEvaluation: Equatable, Sendable {
    public let expression: String
    public let value: Double
    public let formatted: String

    public init(expression: String, value: Double, formatted: String) {
        self.expression = expression
        self.value = value
        self.formatted = formatted
    }
}

/// Safe recursive-descent math & percentage evaluator (supports PT-BR decimal commas,
/// "15% of 890", "25% de 400", "200 + 15%", "200 - 10%", +, -, *, /, ^, parentheses).
public enum QuickMathEngine {
    public static func evaluate(_ rawInput: String) -> MathEvaluation? {
        let trimmed = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Require at least one operator or % so plain numbers like "2026" don't trigger math card
        let hasMathSignal = trimmed.contains(where: { "+-*/^()%".contains($0) })
            || trimmed.lowercased().contains(" of ")
            || trimmed.lowercased().contains(" de ")
        guard hasMathSignal else { return nil }

        let normalized = preprocess(trimmed)
        let tokens = tokenize(normalized)
        guard !tokens.isEmpty else { return nil }

        var parser = Parser(tokens: tokens)
        guard let result = parser.parseExpression(),
              parser.isAtEnd,
              result.isFinite else {
            return nil
        }

        return MathEvaluation(
            expression: trimmed,
            value: result,
            formatted: formatNumber(result)
        )
    }

    private static func preprocess(_ input: String) -> String {
        var s = input
            .replacingOccurrences(of: "×", with: "*")
            .replacingOccurrences(of: "÷", with: "/")
            .replacingOccurrences(of: "−", with: "-")

        // Handle PT-BR format with thousands dot + decimal comma (e.g. "1.200,50" -> "1200.50")
        s = s.replacingOccurrences(
            of: "(\\d)\\.(\\d{3})(?=[.,\\s+\\-*/^)%$])",
            with: "$1$2",
            options: .regularExpression
        )
        // Strip English thousands comma groups (e.g. "1,000" or "1,000,000" -> "1000" / "1000000")
        var prev = ""
        while prev != s {
            prev = s
            s = s.replacingOccurrences(
                of: "(?<=\\d),(\\d{3})(?!\\d)",
                with: "$1",
                options: .regularExpression
            )
        }
        // Convert remaining PT-BR decimal comma between digits (e.g. "12,50" -> "12.50")
        s = s.replacingOccurrences(
            of: "(\\d),(\\d)",
            with: "$1.$2",
            options: .regularExpression
        )

        // "15% of 890" / "15% de 890" -> "(15/100)*890"
        s = s.replacingOccurrences(
            of: "(\\d+(?:\\.\\d+)?)\\s*%\\s*(?:of|de)\\s*",
            with: "($1/100)*",
            options: [.regularExpression, .caseInsensitive]
        )

        // "200 + 15%" -> "200*(1+15/100)", "200 - 15%" -> "200*(1-15/100)"
        s = s.replacingOccurrences(
            of: "(\\d+(?:\\.\\d+)?)\\s*\\+\\s*(\\d+(?:\\.\\d+)?)\\s*%",
            with: "($1*(1+$2/100))",
            options: .regularExpression
        )
        s = s.replacingOccurrences(
            of: "(\\d+(?:\\.\\d+)?)\\s*-\\s*(\\d+(?:\\.\\d+)?)\\s*%",
            with: "($1*(1-$2/100))",
            options: .regularExpression
        )

        // Standalone "50%" -> "(50/100)"
        s = s.replacingOccurrences(
            of: "(\\d+(?:\\.\\d+)?)\\s*%",
            with: "($1/100)",
            options: .regularExpression
        )

        return s
    }

    private enum Token: Equatable {
        case number(Double)
        case plus, minus, mul, div, pow
        case lparen, rparen
    }

    private static func tokenize(_ input: String) -> [Token] {
        var tokens: [Token] = []
        let chars = Array(input)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            if c.isWhitespace {
                i += 1
                continue
            }
            if c.isNumber || c == "." {
                var numStr = ""
                var seenDot = false
                while i < chars.count && (chars[i].isNumber || (chars[i] == "." && !seenDot)) {
                    if chars[i] == "." { seenDot = true }
                    numStr.append(chars[i])
                    i += 1
                }
                guard let val = Double(numStr) else { return [] }
                tokens.append(.number(val))
                continue
            }
            switch c {
            case "+": tokens.append(.plus)
            case "-": tokens.append(.minus)
            case "*": tokens.append(.mul)
            case "/": tokens.append(.div)
            case "^": tokens.append(.pow)
            case "(": tokens.append(.lparen)
            case ")": tokens.append(.rparen)
            default:
                return []
            }
            i += 1
        }
        return tokens
    }

    private struct Parser {
        let tokens: [Token]
        var index: Int = 0
        var depth: Int = 0
        private static let maxDepth = 64

        var isAtEnd: Bool { index >= tokens.count }

        private func peek() -> Token? {
            index < tokens.count ? tokens[index] : nil
        }

        mutating func parseExpression() -> Double? {
            guard depth < Self.maxDepth else { return nil }
            depth += 1
            defer { depth -= 1 }
            guard var left = parseTerm() else { return nil }
            while let op = peek(), op == .plus || op == .minus {
                index += 1
                guard let right = parseTerm() else { return nil }
                left = (op == .plus) ? (left + right) : (left - right)
            }
            return left
        }

        private mutating func parseTerm() -> Double? {
            guard var left = parseUnary() else { return nil }
            while let op = peek(), op == .mul || op == .div {
                index += 1
                guard let right = parseUnary() else { return nil }
                if op == .div {
                    guard right != 0 else { return nil }
                    left /= right
                } else {
                    left *= right
                }
            }
            return left
        }

        private mutating func parseUnary() -> Double? {
            guard depth < Self.maxDepth else { return nil }
            depth += 1
            defer { depth -= 1 }
            if peek() == .minus {
                index += 1
                return parseUnary().map { -$0 }
            }
            if peek() == .plus {
                index += 1
                return parseUnary()
            }
            return parsePower()
        }

        private mutating func parsePower() -> Double? {
            guard var base = parsePrimary() else { return nil }
            if peek() == .pow {
                index += 1
                guard let exp = parseUnary() else { return nil }
                base = Foundation.pow(base, exp)
            }
            return base
        }

        private mutating func parsePrimary() -> Double? {
            guard let tok = peek() else { return nil }
            switch tok {
            case .number(let n):
                index += 1
                return n
            case .lparen:
                index += 1
                guard let inner = parseExpression(), peek() == .rparen else { return nil }
                index += 1
                return inner
            default:
                return nil
            }
        }
    }

    private static func formatNumber(_ value: Double) -> String {
        if abs(value.rounded() - value) < 1e-9 && abs(value) < 1e15 {
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.maximumFractionDigits = 0
            return formatter.string(from: NSNumber(value: value.rounded())) ?? String(Int(value.rounded()))
        }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 0
        formatter.maximumFractionDigits = 4
        return formatter.string(from: NSNumber(value: value)) ?? String(format: "%.4f", value)
    }
}
