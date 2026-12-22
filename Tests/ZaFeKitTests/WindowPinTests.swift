import AppKit
import ScreenCaptureKit
import Testing
@testable import ZaFeKit

@Suite(.serialized) @MainActor
struct WindowPinTests {
    @Test func clickingPreviewCenterFocusesInactivePanel() throws {
        _ = NSApplication.shared
        let shelf = PinShelf(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let preview = WindowPinView(size: CGSize(width: 260, height: 140), filter: SCContentFilter())
        shelf.openWindow(preview)
        let panel = try #require(preview.window)
        defer { panel.close() }
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        panel.resignKey()
        try #require(!panel.isKeyWindow)
        let center = preview.convert(CGPoint(x: preview.bounds.midX, y: preview.bounds.midY), to: nil)
        let click = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: center, modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        panel.sendEvent(click)
        #expect(panel.isKeyWindow)
    }

    @Test func previewHasDockButtonAndTracksMinimization() throws {
        _ = NSApplication.shared
        let shelf = PinShelf(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        let preview = WindowPinView(size: CGSize(width: 260, height: 140), filter: SCContentFilter())
        shelf.openWindow(preview)
        let panel = try #require(preview.window)
        defer { panel.close() }
        let button = try #require(panel.standardWindowButton(.miniaturizeButton))
        try #require(button.isEnabled && !button.isHidden)
        #expect(!shelf.restoreMinimizedPreview())
        #expect(preview.dockThumbnail() == nil)
        var buffer: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
        try #require(CVPixelBufferCreate(nil, 640, 400, kCVPixelFormatType_32BGRA, options, &buffer) == kCVReturnSuccess)
        preview.receive(.complete, buffer: buffer)
        var dockChanges = 0
        shelf.onPreviewDockChange = { dockChanges += 1 }
        // Drive delegate notifications without sending the test runner to the system Dock.
        shelf.windowWillMiniaturize(Notification(name: NSWindow.willMiniaturizeNotification, object: panel))
        #expect(shelf.hasMinimizedPreview)
        let delegate = AppDelegate()
        let app = NSMenu()
        delegate.withStatusMenu(in: app, pins: shelf) { menu in
            #expect(menu.item(withTitle: "恢复画中画") != nil)
            #expect(menu.item(withTitle: "贴图管理") == nil)
        }
        let still = try #require((panel.dockTile.contentView as? NSImageView)?.image)
        #expect(still.size == CGSize(width: 256, height: 160))
        preview.receive(.complete, buffer: buffer)
        #expect((panel.dockTile.contentView as? NSImageView)?.image === still)
        shelf.windowDidDeminiaturize(Notification(name: NSWindow.didDeminiaturizeNotification, object: panel))
        #expect(!shelf.hasMinimizedPreview)
        delegate.withStatusMenu(in: app, pins: shelf) { menu in
            #expect(menu.item(withTitle: "恢复画中画") == nil)
        }
        #expect(panel.dockTile.contentView == nil)
        #expect(dockChanges == 2)
        #expect(!shelf.restoreMinimizedPreview())
    }

    @Test func pickerSkipsOwnAndAuxiliaryWindows() {
        let pid = ProcessInfo.processInfo.processIdentifier
        let size = CGSize(width: 800, height: 500)
        func eligible(_ layer: Int, _ frameSize: CGSize, _ owner: pid_t, onScreen: Bool = true,
                      showOtherDesktops: Bool = false, title: String = "") -> Bool {
            WindowPinSource.eligible(layer: layer, size: frameSize, pid: owner, onScreen: onScreen,
                                     showOtherDesktops: showOtherDesktops, title: title)
        }
        #expect(eligible(0, size, pid + 1))
        #expect(!eligible(0, size, pid))
        #expect(!eligible(1, size, pid + 1))
        #expect(!eligible(0, CGSize(width: 1, height: 1), pid + 1))
        for title in ["我的电脑", "微信"] {
            #expect(!eligible(0, size, pid + 1, onScreen: false, title: title))
            #expect(eligible(0, size, pid + 1, onScreen: false, showOtherDesktops: true, title: title))
        }
        #expect(!eligible(0, size, pid + 1, onScreen: false, showOtherDesktops: true))
        #expect(!eligible(1000, size, pid + 1, onScreen: false, showOtherDesktops: true, title: "我的电脑"))
    }

    @Test func otherDesktopToggleRefreshesAndPersists() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = WindowPinPickerModel(theme: .light, defaults: defaults)
        #expect(!model.showOtherDesktops)
        model.showOtherDesktops = true
        #expect(model.revision == 1)
        let reopened = WindowPinPickerModel(theme: .light, defaults: defaults)
        #expect(reopened.showOtherDesktops)
        reopened.showOtherDesktops = false
        #expect(!WindowPinPickerModel(theme: .light, defaults: defaults).showOtherDesktops)
    }

    @Test func pickerUsesNormalWindowLevelAndCanMove() {
        _ = NSApplication.shared
        let picker = WindowPinPicker(theme: .light) { _ in }
        defer { picker.close() }
        #expect(picker.level == .normal)
        #expect(picker.isMovable)
    }

    @Test func gridNavigationClampsPartialRowsAndResetsWhenFiltering() {
        let model = WindowPinPickerModel(theme: .light)
        #expect(!model.navigating)
        model.move(124, count: 7)
        #expect(model.navigating)
        model.move(125, count: 7)
        #expect(model.index == 4)
        model.move(125, count: 7)
        #expect(model.index == 6)
        model.move(124, count: 7)
        #expect(model.index == 6)
        model.move(126, count: 7)
        model.move(123, count: 7)
        #expect(model.index == 2)
        model.query = "微信"
        #expect(!model.navigating)
        #expect(model.index == 0)
        model.move(125, count: 0)
        #expect(model.index == 0)
    }

    @Test func hiddenPreviewThrottlesWithoutChangingSelectedRate() {
        var settings = WindowPinSettings()
        #expect(settings.fps == 5)
        #expect(WindowPinSettings.rates == [1, 5, 15, 30])
        for rate in WindowPinSettings.rates {
            settings.fps = rate
            settings.visible = false
            #expect(settings.effectiveFPS == 1)
            settings.visible = true
            let config = settings.configuration(size: CGSize(width: 3840, height: 2160))
            #expect(config.minimumFrameInterval == CMTime(value: 1, timescale: Int32(rate)))
            #expect(config.width == 1920 && config.height == 1080)
            #expect(config.preservesAspectRatio && !config.capturesAudio && !config.captureMicrophone)
        }
    }

    @Test func stoppedWindowKeepsLastFrameUntilExplicitFreeze() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let shelf = PinShelf(directory: directory)
        let archive = PinArchive(directory: directory)
        _ = NSApplication.shared
        defer {
            for window in NSApp.windows where window.delegate === shelf {
                window.close()
            }
            try? FileManager.default.removeItem(at: directory)
        }
        let preview = WindowPinView(size: CGSize(width: 320, height: 200), filter: SCContentFilter())
        shelf.openWindow(preview)
        let panel = try #require(preview.window)
        defer { if panel.isVisible { panel.close() } }
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        var buffer: CVPixelBuffer?
        let options = [kCVPixelBufferIOSurfacePropertiesKey: [:] as NSDictionary] as CFDictionary
        try #require(CVPixelBufferCreate(nil, 64, 40, kCVPixelFormatType_32BGRA, options, &buffer) == kCVReturnSuccess)
        preview.receive(.complete, buffer: buffer)
        preview.receive(.idle, buffer: nil)
        preview.receive(.suspended, buffer: nil)
        preview.receive(.stopped, buffer: nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        preview.freezeFrame()
        #expect(!panel.isVisible)
        let records = try archive.load()
        try #require(records.count == 1)
        let image = try MarkupDocument.decode(Data(contentsOf: archive.imageURL(records[0].id)))
        #expect(image.width == 64 && image.height == 40)
        #expect(records[0].closedAt == nil)
    }
}
