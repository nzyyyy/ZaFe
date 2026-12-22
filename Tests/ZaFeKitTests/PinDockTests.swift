import AppKit
import Testing
@testable import ZaFeKit

@Suite(.serialized)
struct PinDockTests {
    @Test func outsideEdgesRespectSharedBoundariesAndReleaseDistance() throws {
        let display = CGRect(x: -1200, y: 0, width: 1200, height: 900)
        let area = display.insetBy(dx: 24, dy: 32)
        let neighbor = CGRect(x: 0, y: 300, width: 1500, height: 800)
        let pin = CGRect(x: -350, y: 450, width: 320, height: 200)
        func candidate(_ frame: CGRect, current: PinDockEdge? = nil) -> PinDockEdge? {
            PinDockEdge.candidate(frame, in: area, display: display, neighbors: [neighbor], current: current)
        }
        #expect(candidate(pin) == nil)
        #expect(candidate(pin.offsetBy(dx: 0, dy: -390)) == .right)
        let left = PinDockEdge.left.snapped(pin, in: area)
        #expect(candidate(left.offsetBy(dx: 16, dy: 0)) == .left)
        #expect(candidate(left.offsetBy(dx: 17, dy: 0)) == nil)
        #expect(candidate(left.offsetBy(dx: 32, dy: 0), current: .left) == .left)
        #expect(candidate(left.offsetBy(dx: 33, dy: 0), current: .left) == nil)
        let centered = CGRect(x: -800, y: 300, width: 320, height: 200)
        for edge in PinDockEdge.allCases {
            let snapped = edge.snapped(centered, in: area)
            #expect(edge.distance(snapped, in: area) == 0)
            #expect(area.contains(snapped))
            #expect(PinDockEdge.candidate(snapped, in: area, display: display, neighbors: []) == edge)
            let first = try #require(edge.tabFrame(for: snapped, in: area, avoiding: []))
            let second = try #require(edge.tabFrame(for: snapped, in: area, avoiding: [first]))
            #expect(!first.intersects(second))
            #expect(area.contains(first) && area.contains(second))
            #expect(edge.tabFrame(for: snapped, in: area, avoiding: [area]) == nil)
        }
    }

    @Test func automaticDockCountsVisibleAreaAcrossDisplays() {
        let left = CGRect(x: -1000, y: 0, width: 1000, height: 800)
        let right = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let pin = CGRect(x: -20, y: 100, width: 100, height: 100)
        #expect(!PinLayout.shouldDock(pin.offsetBy(dx: -1, dy: 0), displays: [left]))
        #expect(PinLayout.shouldDock(pin, displays: [left]))
        #expect(!PinLayout.shouldDock(pin, displays: [left, right]))
        #expect(PinLayout.shouldDock(pin.offsetBy(dx: 1000, dy: 0), displays: [left, right]))
        #expect(PinLayout.shouldDock(CGRect(x: -1040, y: -75, width: 100, height: 100), displays: [left, right]))
    }

    @MainActor @Test func releaseKeepsPartialPositionUntilEightyPercentOffscreen() throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.min { $0.frame.minX < $1.frame.minX })
        let frame = CGRect(x: screen.frame.minX + 40, y: screen.visibleFrame.midY, width: 300, height: 160)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shelf = PinShelf(directory: directory)
        defer { shelf.stop() }
        let old = Set(NSApp.windows.map(ObjectIdentifier.init))
        try shelf.openImage(MarkupDocument.decode(samplePNG()), marks: [], near: frame)
        let window = try #require(NSApp.windows.first { !old.contains(ObjectIdentifier($0)) && $0.title == "ZaFe 贴图" })
        func release(_ percent: CGFloat) {
            shelf.beginDrag(window)
            window.setFrame(frame.offsetBy(dx: -40 - 3 * percent, dy: 0), display: true)
            shelf.finishDrag()
        }
        release(79)
        #expect(window.isVisible && shelf.tabs.isEmpty)
        #expect(window.frame.minX == screen.frame.minX - 237)
        release(80)
        #expect(!window.isVisible && shelf.tabs.values.first?.edge == .left)
    }

    @MainActor @Test func dragDockHideRestoreAndDetach() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) })
        let area = screen.visibleFrame
        let neighbors = NSScreen.screens.filter { $0 != screen }.map(\.frame)
        let frame = CGRect(x: area.midX - 120, y: area.midY - 80, width: 240, height: 160)
        let edge = try #require(PinDockEdge.allCases.first {
            $0.isOutside($0.snapped(frame, in: area), display: screen.frame, neighbors: neighbors)
        })
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = PinArchive(directory: directory)
        let shelf = PinShelf(directory: directory)
        let previous = Set(NSApp.windows.map(ObjectIdentifier.init))
        try shelf.openImage(MarkupDocument.decode(samplePNG()), marks: [], near: frame)
        let window = try #require(NSApp.windows.first { !previous.contains(ObjectIdentifier($0)) && $0.title == "ZaFe 贴图" })
        let id = try #require(archive.load().first?.id)
        let snapped = edge.snapped(frame, in: area)
        shelf.beginDrag(window)
        window.setFrame(snapped, display: true)
        shelf.finishDrag()
        #expect(window.isVisible && shelf.tabs[id] == nil)
        let menu = try #require((window.contentView as? PinBody)?.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        let item = try #require(menu.item(withTitle: "收纳到边缘"))
        menu.performActionForItem(at: menu.index(of: item))
        let tab = try #require(shelf.tabs[id])
        #expect(tab.isVisible && !window.isVisible)
        #expect(tab.edge == edge)
        shelf.expand(id)
        #expect(window.isVisible && tab.isVisible)
        shelf.setPinsVisible(false)
        #expect(!window.isVisible && !tab.isVisible)
        shelf.setPinsVisible(true)
        #expect(tab.isVisible && !window.isVisible)
        shelf.stop()
        #expect(!tab.isVisible)
        let saved = try #require(archive.load().first)
        #expect(saved.dockEdge == edge && saved.closedAt == nil)
        #expect(saved.frame.size == frame.size)
        #expect(FileManager.default.fileExists(atPath: archive.imageURL(id).path))

        let restored = PinShelf(directory: directory)
        defer { restored.stop() }
        let old = Set(NSApp.windows.map(ObjectIdentifier.init))
        restored.restoreOpen()
        let newTab = try #require(restored.tabs[id])
        let newWindow = try #require(NSApp.windows.first { !old.contains(ObjectIdentifier($0)) && $0.title == "ZaFe 贴图" })
        #expect(newTab.isVisible && !newWindow.isVisible)
        restored.expand(id)
        restored.beginDrag(newWindow)
        newWindow.setFrame(newWindow.frame.offsetBy(dx: 2, dy: 2), display: true)
        restored.finishDrag()
        #expect(newWindow.isVisible && restored.tabs[id] == nil)
        restored.setPinsVisible(false)
        #expect(!newWindow.isVisible)
        restored.setPinsVisible(true)
        #expect(newWindow.isVisible)
        newWindow.close()
        let closed = try #require(archive.load().first)
        #expect(closed.closedAt != nil && closed.dockEdge == nil)
    }

    @MainActor @Test func hidingBeforeFirstPaintAndEditingAfterExpansion() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.min { $0.frame.minX < $1.frame.minX })
        let area = screen.visibleFrame
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let shelf = PinShelf(directory: directory)
        defer { shelf.stop() }
        let old = Set(NSApp.windows.map(ObjectIdentifier.init))
        let frame = CGRect(x: area.midX - 180, y: area.midY - 120, width: 360, height: 240)
        try shelf.openImage(MarkupDocument.decode(samplePNG()), marks: [], near: frame)
        let window = try #require(NSApp.windows.first { !old.contains(ObjectIdentifier($0)) && $0.title == "ZaFe 贴图" })
        #expect(window.alphaValue == 1)
        shelf.setPinsVisible(false)
        for _ in 0..<100 where window.alphaValue == 0 { try await Task.sleep(for: .milliseconds(30)) }
        #expect(!window.isVisible)
        shelf.setPinsVisible(true)
        #expect(window.isVisible && !window.ignoresMouseEvents && window.alphaValue == 1)
        let archive = PinArchive(directory: directory)
        let saved = try #require(archive.load().first)
        shelf.stop()
        var docked = saved
        docked.dockEdge = .left
        docked.frame = PinDockEdge.left.snapped(frame, in: area)
        try archive.write([docked])
        let restored = PinShelf(directory: directory)
        defer { restored.stop() }
        let previous = Set(NSApp.windows.map(ObjectIdentifier.init))
        restored.restoreOpen()
        let tab = try #require(restored.tabs[saved.id])
        restored.expand(saved.id)
        let panel = try #require(NSApp.windows.first { !previous.contains(ObjectIdentifier($0)) && $0.title == "ZaFe 贴图" })
        let body = try #require(panel.contentView as? PinBody)
        let menu = try #require(body.menu)
        menu.delegate?.menuNeedsUpdate?(menu)
        let item = try #require(menu.item(withTitle: "显示标注工具"))
        #expect(menu.item(withTitle: "解除边缘停靠") != nil)
        menu.performActionForItem(at: menu.index(of: item))
        try #require(body.tools != nil)
        try await Task.sleep(for: .milliseconds(650))
        #expect(panel.isVisible && tab.isVisible)
        restored.setPinsVisible(false)
        restored.setPinsVisible(true)
        restored.expand(saved.id)
        #expect(panel.isVisible && body.tools != nil)
        panel.close()
    }

    @MainActor @Test func lockedPassThroughPinCanStillExpandAndRetract() async throws {
        _ = NSApplication.shared
        let screen = try #require(NSScreen.screens.min { $0.frame.minX < $1.frame.minX })
        let area = screen.visibleFrame
        let y = NSEvent.mouseLocation.y > area.midY ? area.minY + 30 : area.maxY - 200
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = PinArchive(directory: directory)
        let pin = PinRecord(id: UUID(), content: .text("锁定贴图"),
                            frame: CGRect(x: area.minX, y: y, width: 280, height: 160),
                            dockEdge: .left, locked: true, passesMouse: true)
        try archive.write([pin])
        let old = Set(NSApp.windows.map(ObjectIdentifier.init))
        let shelf = PinShelf(directory: directory)
        defer { shelf.stop() }
        shelf.restoreOpen()
        let tab = try #require(shelf.tabs[pin.id])
        let window = try #require(NSApp.windows.first { !old.contains(ObjectIdentifier($0)) && $0.title == "ZaFe 贴图" })
        #expect(!tab.ignoresMouseEvents && window.ignoresMouseEvents && !window.isMovable)
        shelf.expand(pin.id)
        #expect(window.isVisible && window.ignoresMouseEvents)
        shelf.undock(pin.id)
        #expect(shelf.tabs[pin.id] != nil)
        for _ in 0..<25 where window.isVisible { try await Task.sleep(for: .milliseconds(60)) }
        #expect(tab.isVisible && !window.isVisible)
        shelf.disablePassThrough()
        #expect(!window.ignoresMouseEvents)
        shelf.expand(pin.id)
        window.close()
        #expect(shelf.tabs.isEmpty)
    }
}
