import AppKit

/// Freeze the scope and labels together while NSMenu runs its tracking loop.
struct LibraryBatch: Equatable {
    let ids: Set<UUID>
    let favorites: Set<UUID>
    let permanent: Set<UUID>
    let trash: Bool

    init(_ records: [LibraryRecord], trash: Bool) {
        ids = Set(records.map(\.id))
        favorites = Set(records.filter(\.isFavorite).map(\.id))
        permanent = Set(records.filter { !$0.isProtected }.map(\.id))
        self.trash = trash
    }

    var actionTitle: String {
        if trash { return "恢复 \(ids.count) 项" }
        if favorites == ids { return "取消收藏 \(ids.count) 项" }
        if favorites.isEmpty { return "收藏 \(ids.count) 项" }
        return "收藏剩余 \(ids.count - favorites.count) 项"
    }

    var deleteTitle: String {
        if trash { return "彻底删除 \(ids.count) 项…" }
        if permanent.isEmpty { return "移到最近删除（\(ids.count) 项）…" }
        if permanent == ids { return "永久删除 \(ids.count) 项…" }
        return "删除 \(ids.count) 项…"
    }
}

@MainActor
final class RecordMenu: NSObject {
    enum Command: String {
        case restore, delete, copy, convert, star
        case preview = "open-preview", pin = "pin-record", save = "save-image", index = "index-image"
        case open = "open-file", reveal = "reveal-file", path = "copy-path"
        case edit = "open-native-note", desktop = "desktop-note"
    }
    private var command: Command?

    func chooseCommand(for record: LibraryRecord) -> Command? {
        chooseCommand(in: makeMenu(for: record))
    }

    func chooseCommand(in menu: NSMenu) -> Command? {
        command = nil
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        return command
    }

    func makeMenu(for record: LibraryRecord) -> NSMenu { makeMenu(single: record, batch: nil) }

    func makeMenu(for batch: LibraryBatch) -> NSMenu { makeMenu(single: nil, batch: batch) }

    private func makeMenu(single: LibraryRecord?, batch: LibraryBatch?) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ command: Command) {
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command.rawValue
        }
        if let batch {
            menu.addItem(withTitle: "已选择 \(batch.ids.count) 项", action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(.separator())
            add(batch.actionTitle, batch.trash ? .restore : .star)
            menu.addItem(.separator())
            add(batch.deleteTitle, .delete)
            return menu
        }
        guard let record = single else { return menu }
        if record.deletedAt != nil {
            add("恢复", .restore)
            add("彻底删除…", .delete)
            return menu
        }
        if record.kind != .note {
            add("复制", .copy)
            add("快速查看", .preview)
            add("贴到桌面", .pin)
        }
        switch record.kind {
        case .text: add("转为便签", .convert)
        case .image:
            add("图片另存为…", .save)
            add(record.ocrStateRaw == nil ? "识别文字并加入搜索" : "重新识别文字", .index)
        case .files:
            add("打开", .open)
            add("Finder 中显示", .reveal)
            add("复制路径", .path)
        case .note:
            add("复制正文", .copy)
            menu.items.last?.isEnabled = !record.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            add("编辑便签", .edit)
            add("放到桌面", .desktop)
        }
        menu.addItem(.separator())
        add(record.isFavorite ? "取消收藏" : "收藏", .star)
        add(record.isProtected ? "移到最近删除" : "彻底删除…", .delete)
        return menu
    }

    @objc private func choose(_ sender: NSMenuItem) {
        command = (sender.representedObject as? String).flatMap(Command.init(rawValue:))
    }
}
