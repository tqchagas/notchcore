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
        #expect(QuickMathEngine.evaluate("1,000 + 500")?.value == 1500)
        #expect(QuickMathEngine.evaluate("-2^2")?.value == -4)
        #expect(QuickMathEngine.evaluate("(-2)^2")?.value == 4)
        #expect(QuickMathEngine.evaluate(String(repeating: "(", count: 200) + "1" + String(repeating: ")", count: 200)) == nil)
        #expect(QuickMathEngine.evaluate("10 / 0") == nil)
        #expect(QuickMathEngine.evaluate("hello world") == nil)
    }

    @Test("QuicklinkItem resolves {query} templates with URL encoding")
    func quicklinkResolution() {
        let link = QuicklinkItem(alias: "g", name: "Google", urlTemplate: "https://www.google.com/search?q={query}")
        let resolved = link.resolvedURL(query: "swift 6 concurrency")
        #expect(resolved?.absoluteString == "https://www.google.com/search?q=swift%206%20concurrency")

        let special = link.resolvedURL(query: "c++ & swift=6")
        #expect(special?.absoluteString == "https://www.google.com/search?q=c%2B%2B%20%26%20swift%3D6")
    }

    @Test("parseClipboardQuery activates Raycast-style clipboard browsing on clip/clipboard/cb prefixes")
    func clipboardQueryParsing() {
        #expect(CommandPaletteModule.parseClipboardQuery("cli") == "")
        #expect(CommandPaletteModule.parseClipboardQuery("clip") == "")
        #expect(CommandPaletteModule.parseClipboardQuery("clipboard") == "")
        #expect(CommandPaletteModule.parseClipboardQuery("clipboard swift test") == "swift test")
        #expect(CommandPaletteModule.parseClipboardQuery("cb api key") == "api key")
        #expect(CommandPaletteModule.parseClipboardQuery("swift") == nil)
        #expect(CommandPaletteModule.parseClipboardQuery("cl") == nil)
    }

    @Test("parseScreenshotQuery activates Raycast-style screenshot options on screenshot/shot/ss/capture/captura and typos")
    func screenshotQueryParsing() {
        #expect(CommandPaletteModule.parseScreenshotQuery("screenshot") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("screenshots") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("scre") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("shot") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("ss") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("captura") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("capture") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("print") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("sceenshot") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("scheenshot") == "")
        #expect(CommandPaletteModule.parseScreenshotQuery("screenshot window") == "window")
        #expect(CommandPaletteModule.parseScreenshotQuery("shot full") == "full")
        #expect(CommandPaletteModule.parseScreenshotQuery("clipboard") == nil)
        #expect(CommandPaletteModule.parseScreenshotQuery("swift") == nil)
    }
}
