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

    @Test("ClipboardStore pruneUnpinned removes rows from both items and FTS and deletes orphaned media files")
    func storePrunesItemsAndOrphanMedia() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let oldImg = dir.appendingPathComponent("old.png")
        try Data([0x89, 0x50]).write(to: oldImg)

        let store = ClipboardStore(dbURL: dir.appendingPathComponent("clip.sqlite"))
        try await store.open()

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        try await store.insert(ClipboardEntry(id: "e1", kind: .image, plainText: "oldest alpha", imagePath: oldImg.path, createdAt: t0), maxUnpinned: 2)
        try await store.insert(ClipboardEntry(id: "e2", kind: .text, plainText: "middle beta", createdAt: t0.addingTimeInterval(10)), maxUnpinned: 2)
        try await store.insert(ClipboardEntry(id: "e3", kind: .text, plainText: "newest gamma", createdAt: t0.addingTimeInterval(20)), maxUnpinned: 2)

        let all = await store.search(query: "")
        #expect(all.map(\.id) == ["e3", "e2"])
        let oldHit = await store.search(query: "oldest")
        #expect(oldHit.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: oldImg.path))

        await store.close()
    }

    @Test("showCopyToast defaults to true and persists toggle changes in UserDefaults")
    @MainActor
    func showCopyToastPersistence() throws {
        let suiteName = "com.notchcore.test.clipboard.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let dbURL = dir.appendingPathComponent("clip.sqlite")

        let first = ClipboardModule(dbURL: dbURL, userDefaults: defaults)
        #expect(first.showCopyToast == true)

        first.showCopyToast = false
        let reloaded = ClipboardModule(dbURL: dbURL, userDefaults: defaults)
        #expect(reloaded.showCopyToast == false)
    }
}
