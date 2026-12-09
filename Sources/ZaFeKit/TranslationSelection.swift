import AppKit
import ApplicationServices

/// Reads the text currently selected in another application.
///
/// Accessibility is tried first because it has no side effects. Apps that do not
/// expose `AXSelectedText` (Firefox, Word, WeChat, some Electron and PDF apps) are
/// handled like EasyDict: invoke the app's own Copy command, wait for the pasteboard
/// to change, and put the previous clipboard content back afterwards.
struct TranslationSelection: Sendable {
    let text: String

    static func read(pid: pid_t, clipboard: ClipboardMonitor) async -> Self? {
        let element = focusedElement(pid: pid)
        if let element, isSecureField(element) { return nil }
        if let element, let text = selectedText(of: element) { return Self(text: text) }
        return await readByCopying(pid: pid, clipboard: clipboard)
    }

    // MARK: Accessibility

    private static func focusedElement(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let focused = attribute(kAXFocusedUIElementAttribute, of: app),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.2)
        return element
    }

    private static func selectedText(of element: AXUIElement) -> String? {
        if let text = attribute(kAXSelectedTextAttribute, of: element) as? String,
           !text.isBlankSelection {
            return text
        }
        // Web areas and some document views only expose the selection through Text Marker APIs.
        var markerRange: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &markerRange) == .success,
              let markerRange else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString,
                                                         markerRange, &value) == .success,
              let text = value as? String, !text.isBlankSelection else { return nil }
        return text
    }

    private static func isSecureField(_ element: AXUIElement) -> Bool {
        attribute(kAXSubroleAttribute, of: element) as? String == (kAXSecureTextFieldSubrole as String)
    }

    // MARK: Copy Command Fallback

    @MainActor
    private static func readByCopying(pid: pid_t, clipboard: ClipboardMonitor) async -> Self? {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              let item = copyMenuItem(pid: pid), isEnabled(item) != false else { return nil }

        let pasteboard = NSPasteboard.general
        let saved = backup(pasteboard)
        var copiedChangeCount: Int?
        clipboard.suspendCapture()
        defer {
            restore(pasteboard, items: saved, ifUnchangedSince: copiedChangeCount)
            clipboard.resumeCapture()
        }

        let initialCount = pasteboard.changeCount
        guard !Task.isCancelled,
              AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { return nil }
        var copiedText: String?
        let deadline = Date().addingTimeInterval(0.4)
        while Date() < deadline, !Task.isCancelled {
            if pasteboard.changeCount != initialCount {
                copiedChangeCount = pasteboard.changeCount
                if let text = pasteboard.string(forType: .string), !text.isBlankSelection {
                    copiedText = text
                    break
                }
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        guard let copiedText else { return nil }
        return Self(text: copiedText)
    }

    private static func copyMenuItem(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let bar = attribute(kAXMenuBarAttribute, of: app),
              CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        return findCopyItem(in: bar as! AXUIElement, depth: 0)
    }

    private static func findCopyItem(in element: AXUIElement, depth: Int) -> AXUIElement? {
        guard depth < 6 else { return nil }
        AXUIElementSetMessagingTimeout(element, 0.2)
        if isCopyItem(element) { return element }
        guard let children = attribute(kAXChildrenAttribute, of: element) as? [AXUIElement] else { return nil }
        for child in children {
            if let item = findCopyItem(in: child, depth: depth + 1) { return item }
        }
        return nil
    }

    private static func isCopyItem(_ element: AXUIElement) -> Bool {
        if attribute(kAXIdentifierAttribute, of: element) as? String == "copy:" { return true }
        guard let title = attribute(kAXTitleAttribute, of: element) as? String,
              copyTitles.contains(title) else { return false }
        return (attribute("AXMenuItemCmdChar", of: element) as? String)?.uppercased() == "C"
    }

    private static func isEnabled(_ element: AXUIElement) -> Bool? {
        (attribute(kAXEnabledAttribute, of: element) as? NSNumber)?.boolValue
    }

    @MainActor
    private static func backup(_ pasteboard: NSPasteboard) -> [NSPasteboardItem] {
        (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
    }

    @MainActor
    private static func restore(_ pasteboard: NSPasteboard, items: [NSPasteboardItem], ifUnchangedSince count: Int?) {
        guard let count, pasteboard.changeCount == count else { return }
        pasteboard.clearContents()
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}

private let copyTitles: Set<String> = [
    "Copy", "复制", "拷贝", "複製", "拷貝", "コピー", "복사",
    "Copier", "Copiar", "Copia", "Kopieren", "Копировать", "Копіювати",
    "Kopiëren", "Kopiera", "Kopioi", "Kopiér", "Kopēt", "Kopijuoti",
    "Copiază", "Kopiuj", "Másolás", "Kopírovat", "Kopírovať", "Kopiraj",
    "Копирај", "Копиране", "Kopyala", "Salin", "Sao chép", "คัดลอก",
    "Αντιγραφή", "העתק", "نسخ", "کپی",
]

private extension String {
    var isBlankSelection: Bool {
        trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
