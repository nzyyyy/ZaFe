import AppKit

@MainActor
final class WebRecordMenu: NSObject {
    private var command: String?

    func show(for record: LibraryRecord) -> [String: Any] {
        command = nil
        let menu = makeMenu(for: record)
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        return ["ok": true, "command": command ?? ""]
    }

    func makeMenu(for record: LibraryRecord) -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ command: String) {
            let item = menu.addItem(withTitle: title, action: #selector(choose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = command
        }
        if record.deletedAt != nil {
            add("恢复", "restore")
            add("彻底删除…", "delete")
            return menu
        }
        if record.kind != .note {
            add("复制", "copy")
            add("快速查看", "open-preview")
            add("贴到桌面", "pin-record")
        }
        switch record.kind {
        case .text: add("转为便签", "convert")
        case .image:
            add("图片另存为…", "save-image")
            add(record.ocrStateRaw == nil ? "识别文字并加入搜索" : "重新识别文字", "index-image")
        case .files:
            add("打开", "open-file")
            add("Finder 中显示", "reveal-file")
            add("复制路径", "copy-path")
        case .note:
            add("编辑便签", "open-native-note")
            add("放到桌面", "desktop-note")
        }
        menu.addItem(.separator())
        add(record.isFavorite ? "取消收藏" : "收藏", "star")
        add("删除", "delete")
        return menu
    }

    @objc private func choose(_ sender: NSMenuItem) {
        command = sender.representedObject as? String
    }
}
