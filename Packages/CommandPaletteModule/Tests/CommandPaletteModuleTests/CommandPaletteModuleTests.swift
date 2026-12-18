import Foundation
import Testing
@testable import CommandPaletteModule

@Suite("CommandPaletteModule Tests")
struct CommandPaletteModuleTests {
    @Test("QuickMathEngine evaluates arithmetic, parentheses, PT-BR commas, and percentages safely")
    func quickMathEvaluations() {
        #expect(QuickMathEngine.evaluate("2 + 3 * 4")?.value == 14)
        #expect(QuickMathEngine.evaluate("(10 + 5) / 3")?.value == 5)
        #expect(QuickMathEngine.evaluate("12,50 * 4")?.value == 50)
        #expect(abs((QuickMathEngine.evaluate("15% of 890")?.value ?? 0) - 133.5) < 0.001)
        #expect(abs((QuickMathEngine.evaluate("25% de 400")?.value ?? 0) - 100.0) < 0.001)
        #expect(abs((QuickMathEngine.evaluate("200 + 15%")?.value ?? 0) - 230.0) < 0.001)
        #expect(QuickMathEngine.evaluate("10 / 0") == nil)
        #expect(QuickMathEngine.evaluate("hello world") == nil)
    }

    @Test("QuicklinkItem resolves {query} templates with URL encoding")
    func quicklinkResolution() {
        let link = QuicklinkItem(alias: "g", name: "Google", urlTemplate: "https://www.google.com/search?q={query}")
        let resolved = link.resolvedURL(query: "swift 6 concurrency")
        #expect(resolved?.absoluteString == "https://www.google.com/search?q=swift%206%20concurrency")
    }
}
