import AppKit

@MainActor
extension CaptureTools {
    func openAccessibilitySettings() {
        openPrivacySettings("Privacy_Accessibility")
    }

    func openPrivacySettings(_ page: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(page)") {
            NSWorkspace.shared.open(url)
        }
    }
}
