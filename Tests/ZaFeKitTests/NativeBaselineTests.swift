import AppKit
import CryptoKit
import Testing
@testable import ZaFeKit

extension TestEnvironment {
    /// 所有附件都在临时目录。只移除本函数刚创建的文件来模拟失效书签。
    @MainActor
    func seedNativeBaseline(imageData: Data? = nil) throws -> [LibraryRecord] {
        store.settings.automaticImageOCR = false
        let date = Calendar.current.startOfDay(for: .now).addingTimeInterval(54000)
        let text = try store.capture(.text("周五设计评审"), now: date, favorite: true)
        let long = try store.capture(.text(String(repeating: "长文本与换行\n", count: 512)), now: date)
        let png = try imageData ?? samplePNG()
        let image = try store.capture(.image(png), now: date)
        let result = ImageOCRTests.sample
        store.saveOCR(image, result: result, layout: try result.encodedLayout())
        func file(_ name: String) throws -> LibraryRecord {
            let url = root.appendingPathComponent(name)
            try Data(name.utf8).write(to: url)
            return try store.capture(.files([url]), now: date)
        }
        let valid = try file("有效.txt")
        let missing = try file("失效.txt")
        try FileManager.default.removeItem(at: root.appendingPathComponent("失效.txt"))
        let note = try #require(store.newNote())
        let attachment = try store.addNoteAttachment(to: note, data: png, originalName: "插图.png")
        try #require(store.updateNote(note, document: NoteDocument(blocks: [.text("图文便签"), .image(attachment)])))
        let deleted = try store.capture(.text("已删除"), now: date, favorite: true)
        try #require(store.delete(deleted, now: date))
        let rows = [text, long, image, valid, missing, note]
        for (index, record) in rows.enumerated() {
            record.touchedAt = date.addingTimeInterval(Double(-index * 780))
        }
        try #require(store.flush())
        return rows
    }
}

@MainActor
struct NativeBaselineTests {
    @Test func isolatedMixedRecords() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let store = env.store
        #expect(store.visibleRecords(query: "", filter: .all).isEmpty)
        #expect(env.pasteboard.name.rawValue.hasPrefix("ZaFeTest-"))
        let rows = try env.seedNativeBaseline()
        #expect(store.visibleRecords(query: "", filter: .all).map(\.id) == rows.map(\.id))
        #expect(store.visibleRecords(query: "refused", filter: .images).first?.id == rows[2].id)
        #expect(store.visibleRecords(query: "", filter: .favorites).first?.id == rows[0].id)
        #expect(store.visibleRecords(query: "", filter: .trash).first?.body == "已删除")
        #expect(rows[5].noteDocumentData != nil)
        let valid = try #require(rows[3].references.first)
        let missing = try #require(rows[4].references.first)
        #expect(try valid.resolved().url.lastPathComponent == "有效.txt")
        #expect(throws: (any Error).self) { try missing.resolved() }
    }

    @Test func quickPanelUsesNativeHostExclusively() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let controller = env.controller
        controller.toggleQuickPanel()
        defer { controller.closeQuickPanel(returnFocus: false) }
        #expect(controller.quickHost is NativeQuickPanelController)
        let panel = try #require(controller.quickHost?.panel)
        #expect(panel.contentView is QuickHostingView)
        #expect(controller.windows.settingsHost == nil)
    }

    @Test func revisionAdvancesForNoteAndClipboardMutations() throws {
        let env = try TestEnvironment()
        defer { env.cleanUp() }
        let store = env.store
        let note = try #require(store.newNote())
        let initial = store.revision
        store.updateNote(note, title: "标题")
        #expect(store.revision > initial)
        let afterTitle = store.revision
        store.updateNote(note, body: "正文")
        #expect(store.revision > afterTitle)
        let afterBody = store.revision
        _ = try store.capture(.text("重复内容"))
        let afterFirstCapture = store.revision
        #expect(afterFirstCapture > afterBody)
        _ = try store.capture(.text("重复内容"))
        #expect(store.revision > afterFirstCapture)
    }

    @Test func relativeTimeFormatting() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = Date.now
        #expect(LibraryTime.string(for: now.addingTimeInterval(30), now: now, calendar: calendar).contains(":"))
        let yesterday = calendar.date(byAdding: .day, value: -1, to: now)!
        #expect(LibraryTime.string(for: yesterday, now: now, calendar: calendar) == "昨天")
    }

    @Test func designReferenceMatchesBaselineHash() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: repo.appendingPathComponent("ZaFe-交互设计稿.html"))
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        #expect(digest == "474e704eeebd79046de2dae958cc689a08f8b88a10259624222b490d25fce8df")
    }
}
