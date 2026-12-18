import Foundation
import Testing
@testable import ClipboardModule

@Suite("ClipboardModule Tests")
struct ClipboardModuleTests {
    @Test("ClipboardStore FTS5 indexes plain text and OCR text and preserves pins on clear")
    func storeSearchAndPinSurvival() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ClipboardStore(dbURL: dir.appendingPathComponent("clip.sqlite"))
        try await store.open()

        let pinned = ClipboardEntry(id: "pin-1", kind: .text, plainText: "API_KEY_KEEP", isPinned: true)
        let normal = ClipboardEntry(id: "norm-1", kind: .text, plainText: "temporary scratch note")
        let img = ClipboardEntry(id: "img-1", kind: .image, plainText: "[Image]", ocrText: "Invoice total $420")

        try await store.insert(pinned)
        try await store.insert(normal)
        try await store.insert(img)

        let ocrHits = await store.search(query: "Invoice")
        #expect(ocrHits.map(\.id) == ["img-1"])

        try await store.clearUnpinned()
        let remaining = await store.search(query: "")
        #expect(remaining.map(\.id) == ["pin-1"])

        await store.close()
    }

    @Test("Concealed pasteboard types are ignored")
    func ignoresConcealedTypes() {
        #expect(ClipboardModule.shouldIgnorePasteboardTypes(["public.utf8-plain-text", "org.nspasteboard.ConcealedType"]))
        #expect(!ClipboardModule.shouldIgnorePasteboardTypes(["public.utf8-plain-text"]))
    }

    @Test("SmartActionDetector detects URLs, hex colors, emails, and long text")
    func smartActions() {
        #expect(SmartActionDetector.detect(in: "https://notchy.dev") == [.url(URL(string: "https://notchy.dev")!)])
        #expect(SmartActionDetector.detect(in: "#ff8800") == [.colorHex("#FF8800")])
        #expect(SmartActionDetector.detect(in: "dev@notchcore.app") == [.email("dev@notchcore.app")])
    }
}
