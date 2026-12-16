import AppKit

@MainActor
extension CaptureTools {
    func openAnnotationSettings() {
        if annotationPreferencesWindow == nil {
            annotationPreferencesWindow = CaptureAnnotationPreferencesWindow { [weak self] in
                self?.openAdvancedAnnotationSettings()
            }
        }
        annotationPreferencesWindow?.present(theme: store.settings.workspaceTheme)
    }

    private func openAdvancedAnnotationSettings() {
        if annotationSettingsWindow == nil {
            let settings = CaptureAnnotationSettings()
            let controller = CaptureOptions(build: settings.build)
            controller.workspaceTheme = store.settings.workspaceTheme
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 335, height: 460),
                                  styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.title = "截图标注设置"
            window.contentViewController = controller
            store.settings.workspaceTheme.apply(to: window, opaque: true)
            window.setContentSize(CGSize(width: 335, height: 460))
            window.center()
            annotationSettingsWindow = window
        }
        if let controller = annotationSettingsWindow?.contentViewController as? CaptureOptions, controller.isViewLoaded {
            controller.rebuild()
        }
        NSApp.activate()
        annotationSettingsWindow?.makeKeyAndOrderFront(nil)
        annotationSettingsWindow?.makeFirstResponder(nil)
    }

    func openAccessibilitySettings() {
        openPrivacySettings("Privacy_Accessibility")
    }

    func openPrivacySettings(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") {
            NSWorkspace.shared.open(url)
        }
    }
}
