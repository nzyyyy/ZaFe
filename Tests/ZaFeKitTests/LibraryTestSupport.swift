import AppKit
import SwiftData
import Testing
import UniformTypeIdentifiers
@testable import ZaFeKit

final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    override func object(forKey key: String) -> Any? { values[key] }
    override func string(forKey key: String) -> String? { values[key] as? String }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func integer(forKey key: String) -> Int { values[key] as? Int ?? 0 }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
}

@MainActor
struct TestLibrary {
    let root: URL
    let settings = AppSettings(defaults: MemoryDefaults())
    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("ZaFeTests-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func store(inMemory: Bool = true) throws -> LibraryStore {
        try LibraryStore(directory: root.appendingPathComponent("Library"), settings: settings, inMemory: inMemory)
    }
    func file(_ name: String = "example.txt", text: String = "original") throws -> URL {
        let url = root.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}


@MainActor
func waitForQuickPanelPresentation(_ controller: AppController, panel: NSWindow) async throws {
    let deadline = ContinuousClock.now + .seconds(10)
    while ContinuousClock.now < deadline {
        if controller.isQuickPanelPresented && panel.alphaValue == 1 { return }
        try await Task.sleep(for: .milliseconds(25))
    }
    _ = try #require(panel.isVisible && !panel.ignoresMouseEvents ? panel : nil)
}

@MainActor
enum SpikeDemo {
    static func records(_ count: Int) throws -> [LibraryRecord] {
        let titles = ["周五设计评审", "swift test --no-parallel", "城市散步路线", "ZaFe 快捷面板",
                      "项目周报 · 第 12 期", "Coffee & Books", "待办清单", "周末书单"]
        let bodies = ["确认交互稿，整理大家的反馈", "串行执行测试", "从美术馆出发，沿河走到旧书店",
                      "核对浅色和深色主题下的文字可读性", "本周进展与下一步计划", "周六上午十点见", "整理照片，备份资料", "设计中的设计"]
        let date = Calendar.current.startOfDay(for: .now)
        return try (0..<count).map { index in
            let i = index % titles.count
            let record = try LibraryRecord(kind: i.isMultiple(of: 2) ? .note : .text, isClipboard: !i.isMultiple(of: 2),
                title: titles[i], body: bodies[i], now: date.addingTimeInterval(Double(54000 - i * 780)))
            record.isFavorite = i == 0 || i == 5
            return record
        }
    }
}
