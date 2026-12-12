import AppKit
import Carbon.HIToolbox
import Observation
import ServiceManagement

enum HotKeyAction: UInt32, CaseIterable, Identifiable {
    case quickPanel = 1, screenshot, pinClipboard, restorePin
    case translateInput, translateClipboard, translateSelection

    var id: UInt32 { rawValue }
    static let captureActions: [Self] = [.screenshot, .pinClipboard, .restorePin]
    static let translationActions: [Self] = [.translateInput, .translateClipboard, .translateSelection]
    var title: String {
        switch self {
        case .quickPanel: "快捷面板"
        case .screenshot: "开始截图"
        case .pinClipboard: "贴剪贴板"
        case .restorePin: "恢复最近贴图"
        case .translateInput: "输入翻译"
        case .translateClipboard: "剪贴板翻译"
        case .translateSelection: "划词翻译"
        }
    }

    var defaultShortcut: HotKeyCombination {
        switch self {
        case .quickPanel: HotKeyCombination(code: 49, modifiers: UInt32(controlKey | optionKey), label: "⌃⌥Space")
        case .screenshot: HotKeyCombination(code: UInt32(kVK_ANSI_1), modifiers: UInt32(optionKey), label: "⌥1")
        case .pinClipboard: HotKeyCombination(code: UInt32(kVK_ANSI_2), modifiers: UInt32(optionKey), label: "⌥2")
        case .restorePin: HotKeyCombination(code: UInt32(kVK_ANSI_3), modifiers: UInt32(optionKey), label: "⌥3")
        case .translateInput: HotKeyCombination(code: UInt32(kVK_ANSI_4), modifiers: UInt32(optionKey), label: "⌥4")
        case .translateClipboard: HotKeyCombination(code: UInt32(kVK_ANSI_5), modifiers: UInt32(optionKey), label: "⌥5")
        case .translateSelection: HotKeyCombination(code: UInt32(kVK_ANSI_6), modifiers: UInt32(optionKey), label: "⌥6")
        }
    }
}

@MainActor
final class GlobalHotKey {
    private var references: [HotKeyAction: (reference: EventHotKeyRef, shortcut: HotKeyCombination, id: UInt32)] = [:]
    private var nextID: UInt32 = 0
    private var handler: EventHandlerRef?
    var onPress: ((HotKeyAction) -> Void)?

    init() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let id = GlobalHotKey.hotKeyID(event) else {
                return OSStatus(eventNotHandledErr)
            }
            MainActor.assumeIsolated {
                let owner = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                if let action = owner.references.first(where: { $0.value.id == id })?.key {
                    owner.onPress?(action)
                }
            }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    func register(_ action: HotKeyAction, shortcut: HotKeyCombination) throws {
        if references[action]?.shortcut.matches(shortcut) == true { return }
        nextID &+= 1
        var candidate: EventHotKeyRef?
        let status = RegisterEventHotKey(shortcut.code, shortcut.modifiers, EventHotKeyID(signature: 0x5A614665, id: nextID),
                                         GetApplicationEventTarget(), UInt32(kEventHotKeyExclusive), &candidate)
        guard status == noErr, let candidate else {
            throw NSError(domain: "ZaFe.HotKey", code: Int(status), userInfo: [NSLocalizedDescriptionKey: "快捷键已被占用或不受系统支持，请换一个组合。"])
        }
        if let old = references[action] { UnregisterEventHotKey(old.reference) }
        references[action] = (candidate, shortcut, nextID)
    }

    func registeredShortcut(for action: HotKeyAction) -> HotKeyCombination? { references[action]?.shortcut }

    private nonisolated static func hotKeyID(_ event: EventRef?) -> UInt32? {
        var id = EventHotKeyID()
        guard let event, GetEventClass(event) == kEventClassKeyboard, GetEventKind(event) == kEventHotKeyPressed,
              GetEventParameter(event, OSType(kEventParamDirectObject), OSType(typeEventHotKeyID), nil,
                                MemoryLayout<EventHotKeyID>.size, nil, &id) == noErr,
              id.signature == 0x5A614665 else { return nil }
        return id.id
    }

    // AppKit's menu loop can leave Carbon hot keys queued until tracking ends.
    static func takeQueuedPress(id: UInt32) -> Bool {
        var expected = id
        let queue = GetMainEventQueue()
        guard let event = FindSpecificEventInQueue(queue, { event, context in
            guard let context else { return false }
            return DarwinBoolean(GlobalHotKey.hotKeyID(event) == context.load(as: UInt32.self))
        }, &expected) else { return false }
        return RemoveEventFromQueue(queue, event) == noErr
    }

    func trackScreenshotDuringMenu() -> Timer? {
        guard let id = references[.screenshot]?.id else { return nil }
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                if Self.takeQueuedPress(id: id) { self?.onPress?(.screenshot) }
            }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        return timer
    }

    func stop() {
        for binding in references.values { UnregisterEventHotKey(binding.reference) }
        if let handler { RemoveEventHandler(handler) }
        references.removeAll()
        handler = nil
    }
}

@MainActor @Observable
final class LoginItemSettings {
    private(set) var enabled = false
    private(set) var needsApproval = false
    var error: String?

    init() { refresh() }
    func refresh() {
        let status = SMAppService.mainApp.status
        enabled = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }
    func setEnabled(_ value: Bool) {
        do {
            if value { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch { self.error = "登录启动未更改：\(error.localizedDescription)" }
        refresh()
    }
    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}

struct HotKeyCombination: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let label: String

    init(code: UInt32, modifiers: UInt32, label: String) {
        self.code = code
        self.modifiers = modifiers
        self.label = label
    }

    func matches(_ other: Self) -> Bool { code == other.code && modifiers == other.modifiers }

    @MainActor
    func apply(to item: NSMenuItem) {
        // Resolve the unmodified key using the keyboard layout, without posting the event.
        guard let key = CGKeyCode(exactly: code),
              let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true) else { return }
        event.flags = []
        item.keyEquivalent = NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        item.keyEquivalentModifierMask = flags
    }

    init?(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard !flags.intersection([.control, .option, .command]).isEmpty,
              ![54, 55, 56, 57, 58, 59, 60, 61, 62, 63].contains(Int(event.keyCode)) else { return nil }
        code = UInt32(event.keyCode)
        var modifiers: UInt32 = 0
        var label = ""
        if flags.contains(.control) { modifiers |= UInt32(controlKey); label += "⌃" }
        if flags.contains(.option) { modifiers |= UInt32(optionKey); label += "⌥" }
        if flags.contains(.shift) { modifiers |= UInt32(shiftKey); label += "⇧" }
        if flags.contains(.command) { modifiers |= UInt32(cmdKey); label += "⌘" }
        self.modifiers = modifiers
        let names: [UInt16: String] = [49: "Space", 36: "Return", 48: "Tab", 51: "Delete", 123: "←", 124: "→", 125: "↓", 126: "↑"]
        self.label = label + (names[event.keyCode] ?? event.charactersIgnoringModifiers?.uppercased() ?? "\(event.keyCode)")
    }
}
