import AppKit
import Testing
@testable import ZaFeKit

extension WebTestEnvironment {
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
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        let store = env.store
        #expect(store.visibleRecords(query: "", filter: .all).isEmpty)
        #expect(env.pasteboard.name.rawValue.hasPrefix("ZaFeWebTest-"))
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

    @Test func quickPanelHostsAreExclusive() throws {
        let env = try WebTestEnvironment()
        defer { env.cleanUp() }
        let native = QuickPanel.makeWindow()
        native.installBaseline(rows: try SpikeDemo.records(8))
        #expect(native.contentView is PanelHostingView<SpikeDemo>)
        #expect(findWebView(in: native.contentView) == nil)
        let product = QuickPanel.makeWindow()
        let web = WebQuickPanelController(controller: env.controller, panel: product)
        defer { web.close() }
        #expect(findWebView(in: product.contentView) != nil)
        #expect(!(product.contentView is PanelHostingView<SpikeDemo>))
    }
}
