import AppKit
import ScreenCaptureKit

@MainActor
extension CaptureTools {
    nonisolated static func captureWithScreenCaptureKit(
        _ sizes: [(CGDirectDisplayID, Int, Int)]
    ) async throws -> [CGDirectDisplayID: CGImage] {
        try Task.checkCancellation()
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        var snapshots: [CGDirectDisplayID: CGImage] = [:]
        for (id, width, height) in sizes {
            try Task.checkCancellation()
            guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
            let config = SCStreamConfiguration()
            config.width = width
            config.height = height
            config.showsCursor = false
            let filter = SCContentFilter(display: display, excludingWindows: [])
            snapshots[id] = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        }
        guard !snapshots.isEmpty else { throw CaptureFailure.displayUnavailable }
        return snapshots
    }

    static func visibleWindows() -> [CaptureWindow] {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return selectionWindows(from: windows)
    }

    static func selectionWindows(from windows: [[String: Any]]) -> [CaptureWindow] {
        windows.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int,
                  let processID = window[kCGWindowOwnerPID as String] as? Int32,
                  let bounds = window[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: bounds), rect.width >= 20, rect.height >= 20,
                  (window[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { return nil }
            let isMenuBar = layer == NSWindow.Level.mainMenu.rawValue
            guard isMenuBar || layer == NSWindow.Level.normal.rawValue ||
                    layer == NSWindow.Level.popUpMenu.rawValue ||
                    (processID == ProcessInfo.processInfo.processIdentifier && layer == NSWindow.Level.floating.rawValue)
            else { return nil }
            var target = CaptureWindow(processID: processID, frame: rect, isMenuBar: isMenuBar)
            if (layer == NSWindow.Level.normal.rawValue || layer == NSWindow.Level.floating.rawValue),
               let number = window[kCGWindowNumber as String] as? NSNumber,
               let id = CGWindowID(exactly: number), id != kCGNullWindowID {
                let app = window[kCGWindowOwnerName as String] as? String ?? "窗口"
                let title = window[kCGWindowName as String] as? String ?? ""
                let name = title.isEmpty || title == app ? app : "\(app) · \(title)"
                target.recordingWindow = RecordingWindow(id: id, processID: processID, name: name)
            }
            return target
        }
    }
}
