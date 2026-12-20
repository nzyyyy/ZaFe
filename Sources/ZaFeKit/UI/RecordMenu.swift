import AppKit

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
        command = nil
        let menu = makeMenu(for: record)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        return command
    }

    func makeMenu(for record: LibraryRecord) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        func add(_ title: String, _ command: Command) {
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command.rawValue
        }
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
