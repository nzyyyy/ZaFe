import AppKit
import Carbon.HIToolbox
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct PinManagementTests {
    private func panel(_ shelf: PinShelf, frame: CGRect) throws -> NSWindow {
        let old = Set(NSApp.windows.map(ObjectIdentifier.init))
        try shelf.openImage(MarkupDocument.decode(samplePNG()), marks: [], near: frame)
        return try #require(NSApp.windows.first { !old.contains(ObjectIdentifier($0)) && $0.title == "ZaFe 贴图" })
    }

    private func positions() throws -> (center: CGRect, docked: CGRect) {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) })
        let area = screen.visibleFrame
        let frame = CGRect(x: area.midX - 150, y: area.midY - 100, width: 300, height: 200)
        let neighbors = NSScreen.screens.filter { $0 != screen }.map(\.frame)
        let edge = try #require(PinDockEdge.allCases.first {
            $0.isOutside($0.snapped(frame, in: area), display: screen.frame, neighbors: neighbors)
        })
        return (frame, edge.snapped(frame, in: area))
    }

    @Test func statusMenuShowsOnlyAvailablePinActions() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shelf = PinShelf(directory: directory)
        defer { shelf.stop() }
        let delegate = AppDelegate()
        let root = NSMenu()
        let app = NSMenu()
        root.addItem(withTitle: "ZaFe", action: nil, keyEquivalent: "").submenu = app
        let note = app.addItem(withTitle: "新建便签", action: nil, keyEquivalent: "n")
        let files = app.addItem(withTitle: "添加文件…", action: nil, keyEquivalent: "o")
        try delegate.withStatusMenu(in: app, pins: shelf) { menu in
            #expect(menu === root.items.first?.submenu)
            #expect(menu.items.filter { !$0.isSeparatorItem }.map(\.title) == [
                "打开管理窗口", "新建桌面便签", "开始截图", "贴剪贴板", "窗口画中画…", "翻译", "设置…", "退出 ZaFe"
            ])
            #expect(menu.items.filter(\.isSeparatorItem).count == 2)
            let translations = try #require(menu.item(withTitle: "翻译")?.submenu)
            #expect(translations.items.map(\.title) == HotKeyAction.translationActions.map(\.title))
            for item in translations.items {
                #expect(item.target === delegate && item.action != nil)
                #expect(HotKeyAction(rawValue: UInt32(item.tag))?.title == item.title)
            }
        }
        #expect(app.items == [note, files])
        #expect(app.items.map(\.keyEquivalent) == ["n", "o"])
        func actions() -> [String] {
            delegate.withStatusMenu(in: app, pins: shelf) { menu in
                let submenu = menu.item(withTitle: "贴图管理")?.submenu
                return submenu?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
            }
        }
        let frame = CGRect(x: 120, y: 120, width: 300, height: 200)
        let first = try panel(shelf, frame: frame)
        #expect(actions() == ["隐藏全部贴图"])
        shelf.setPinsVisible(false)
        #expect(actions() == ["显示全部贴图"])
        shelf.beginPeek()
        #expect(actions() == ["显示全部贴图"])
        shelf.endPeek()
        let second = try panel(shelf, frame: frame)
        #expect(actions() == ["平铺贴图", "-", "显示全部贴图", "隐藏全部贴图"])
        shelf.tile()
        #expect(actions() == ["平铺贴图", "恢复上次排列", "-", "隐藏全部贴图"])
        shelf.restoreLayout()
        let context = try #require(second.contentView?.menu)
        context.delegate?.menuNeedsUpdate?(context)
        for title in ["锁定", "开启鼠标穿透"] {
            let item = try #require(context.item(withTitle: title))
            context.performActionForItem(at: context.index(of: item))
        }
        #expect(actions() == ["显示全部贴图", "隐藏全部贴图", "解除所有贴图的鼠标穿透"])
        shelf.disablePassThrough()
        second.close()
        #expect(actions() == ["恢复最近贴图", "-", "显示全部贴图"])
        first.close()
        #expect(actions() == ["恢复最近贴图"])
    }

    @Test func stackWheelTileUndoPeekAndReopen() throws {
        let (frame, docked) = try positions()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = PinArchive(directory: directory)
        let shelf = PinShelf(directory: directory)
        defer { shelf.stop() }
        let first = try panel(shelf, frame: frame)
        let second = try panel(shelf, frame: frame)
        let ids = try archive.load().map(\.id)
        try #require(ids.count == 2)
        for (id, window) in zip(ids, [first, second]) {
            window.setFrame(docked, display: true)
            try #require(shelf.stash(id))
        }
        let tab = try #require(shelf.tabs[ids[0]])
        let source = try #require(shelf.tabs[ids[1]])
        try #require(source !== tab)
        let button = try #require(source.contentView)
        let start = CGPoint(x: source.frame.width / 2, y: source.frame.height / 2)
        let end = source.convertPoint(fromScreen: CGPoint(x: tab.frame.midX, y: tab.frame.midY))
        func event(_ type: NSEvent.EventType, _ point: CGPoint) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: source.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        button.mouseDown(with: try event(.leftMouseDown, start))
        button.mouseDragged(with: try event(.leftMouseDragged, end))
        #expect(shelf.tabs[ids[1]] !== tab)
        button.mouseUp(with: try event(.leftMouseUp, end))
        try #require(shelf.tabs[ids[1]] === tab)
        #expect(tab.selected == ids[1])
        let event = try #require(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                         wheel1: 1, wheel2: 0, wheel3: 0))
        let wheel = try #require(NSEvent(cgEvent: event))
        tab.sendEvent(wheel)
        #expect(tab.selected == ids[0])
        #expect(first.isVisible && !second.isVisible)
        tab.sendEvent(wheel)
        #expect(tab.selected == ids[0])
        #expect(shelf.pinVisibility.visible && !shelf.pinVisibility.hidden)
        shelf.tile()
        #expect(shelf.canRestoreLayout && shelf.tabs.isEmpty)
        #expect(first.isVisible && second.isVisible && !first.frame.intersects(second.frame))
        shelf.restoreLayout()
        #expect(!shelf.canRestoreLayout && shelf.tabs[ids[0]] === shelf.tabs[ids[1]])
        #expect(first.isVisible && !second.isVisible)
        shelf.setPinsVisible(false)
        let original = [first.frame, second.frame]
        shelf.beginPeek()
        shelf.beginPeek()
        #expect(first.isVisible && second.isVisible && !first.frame.intersects(second.frame))
        #expect(first.ignoresMouseEvents && second.ignoresMouseEvents)
        shelf.endPeek()
        #expect(!first.isVisible && !second.isVisible)
        #expect([first.frame, second.frame] == original)
        #expect(!first.ignoresMouseEvents && !second.ignoresMouseEvents)
        shelf.stop()
        let saved = try archive.load()
        #expect(saved.allSatisfy { $0.stackSelection == ids[0] && $0.closedAt == nil })
        let restored = PinShelf(directory: directory)
        defer { restored.stop() }
        restored.restoreOpen()
        let shared = try #require(restored.tabs[ids[0]])
        #expect(shared === restored.tabs[ids[1]])
        #expect(shared.selected == ids[0])
        restored.step(ids[0], by: 1)
        #expect(shared.selected == ids[1])
        restored.splitStack(ids[1])
        let other = try #require(restored.tabs[ids[0]])
        #expect(other !== shared && !other.frame.intersects(shared.frame))
        restored.undock(ids[1])
        #expect(restored.tabs.count == 1)
    }

    @Test func alignmentAndGridKeepVisibleWindowsSeparate() {
        let area = CGRect(x: -1440, y: 30, width: 1440, height: 800)
        let a = CGRect(x: -1200, y: 150, width: 300, height: 180)
        let b = a.offsetBy(dx: 305, dy: 5)
        #expect(PinLayout.aligned(b, to: [a], in: area) == a.offsetBy(dx: 308, dy: 0))
        let far = b.offsetBy(dx: 80, dy: 0)
        #expect(PinLayout.aligned(far, to: [a], in: area) == far)
        for count in 1...20 {
            let frames = PinLayout.grid(count: count, in: area)
            #expect(frames.count == count)
            for (index, frame) in frames.enumerated() {
                #expect(area.contains(frame))
                #expect(!frames.prefix(index).contains(where: { $0.intersects(frame) }))
            }
        }
    }

    @Test func desktopNoteDockRestoresAndDoesNotDeleteNote() throws {
        let environment = try TestEnvironment()
        defer { environment.cleanUp() }
        let (frame, docked) = try positions()
        let note = try #require(environment.store.newNote())
        let manager = environment.controller.desktopNotes
        manager.show(note)
        let window = try #require(manager.panels[note.id])
        manager.beginDrag(window)
        window.setFrame(docked, display: true)
        manager.finishDrag()
        #expect(manager.tabs[note.id]?.isVisible == true && !window.isVisible)
        manager.stop()
        manager.restore()
        let restored = try #require(manager.panels[note.id])
        #expect(manager.tabs[note.id]?.isVisible == true && !restored.isVisible)
        manager.show(note)
        #expect(restored.isVisible && manager.tabs[note.id]?.isVisible == false)
        manager.beginDrag(restored)
        restored.setFrame(frame, display: true)
        manager.finishDrag()
        #expect(manager.tabs.isEmpty && restored.state.dockEdge == nil)
        restored.performClose(nil)
        #expect(note.deletedAt == nil && manager.panels.isEmpty)
    }

    @Test func carbonPressAndReleaseUseSeparateCallbacks() throws {
        _ = NSApplication.shared
        let hotKey = GlobalHotKey()
        defer { hotKey.stop() }
        let shortcut = HotKeyCombination(code: UInt32(kVK_F19), modifiers: UInt32(shiftKey | optionKey | cmdKey | controlKey), label: "Test")
        try hotKey.register(.peekPins, shortcut: shortcut)
        var actions: [String] = []
        hotKey.onPress = { actions.append("press-\($0.rawValue)") }
        hotKey.onRelease = { actions.append("release-\($0.rawValue)") }
        for kind in [kEventHotKeyPressed, kEventHotKeyReleased] {
            var created: EventRef?
            try #require(CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kind), GetCurrentEventTime(), 0, &created) == noErr)
            let event = try #require(created)
            defer { ReleaseEvent(event) }
            var key = EventHotKeyID(signature: 0x5A614665, id: 1)
            try #require(SetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID),
                                          MemoryLayout<EventHotKeyID>.size, &key) == noErr)
            try #require(SendEventToEventTarget(event, GetApplicationEventTarget()) == noErr)
        }
        #expect(actions == ["press-8", "release-8"])
    }
}
