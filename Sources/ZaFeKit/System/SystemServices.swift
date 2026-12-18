import AppKit
import Carbon.HIToolbox
import Observation
import ServiceManagement

enum HotKeyAction: UInt32, CaseIterable, Identifiable {
    case quickPanel = 1, screenshot, pinClipboard, restorePin
    case translateInput, translateClipboard, translateSelection
    case peekPins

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
        case .peekPins: "按住显示全部贴图"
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
        case .peekPins: HotKeyCombination(code: UInt32(kVK_ANSI_7), modifiers: UInt32(optionKey), label: "⌥7")
        }
    }
}

@MainActor
final class GlobalHotKey {
    private var references: [HotKeyAction: (reference: EventHotKeyRef, shortcut: HotKeyCombination, id: UInt32)] = [:]
    private var nextID: UInt32 = 0
    private var handler: EventHandlerRef?
    private var releaseCheck: Task<Void, Never>?
    var onPress: ((HotKeyAction) -> Void)?
    var onRelease: ((HotKeyAction) -> Void)?

    init() {
        var types = [kEventHotKeyPressed, kEventHotKeyReleased].map {
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32($0))
        }
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let userData, let event, let id = GlobalHotKey.hotKeyID(event) else {
                return OSStatus(eventNotHandledErr)
            }
            let released = GetEventKind(event) == kEventHotKeyReleased
            MainActor.assumeIsolated {
                let owner = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
                if let action = owner.references.first(where: { $0.value.id == id })?.key {
                    if released {
                        if action == .peekPins { owner.releaseCheck?.cancel() }
                        owner.onRelease?(action)
                    } else {
                        owner.onPress?(action)
                        if action == .peekPins { owner.watchModifiers() }
                    }
                }
            }
            return noErr
        }, types.count, &types, Unmanaged.passUnretained(self).toOpaque(), &handler)
    }

    // Also end a hold if a menu or a session change swallowed the Carbon key-up.
    private func watchModifiers() {
        releaseCheck?.cancel()
        guard let required = references[.peekPins]?.shortcut.flags, !required.isEmpty else { return }
        releaseCheck = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
                guard let self else { return }
                if !NSEvent.modifierFlags.isSuperset(of: required) {
                    onRelease?(.peekPins)
                    return
                }
            }
        }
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
        guard let event, GetEventClass(event) == kEventClassKeyboard,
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
            guard let context, let event, GetEventKind(event) == kEventHotKeyPressed else { return false }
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
        releaseCheck?.cancel()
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

    private let readStatus: () -> SMAppService.Status
    private let update: (Bool) throws -> Void

    init(readStatus: @escaping () -> SMAppService.Status = { SMAppService.mainApp.status },
         update: @escaping (Bool) throws -> Void = { enabled in
             if enabled { try SMAppService.mainApp.register() }
             else { try SMAppService.mainApp.unregister() }
         }) {
        self.readStatus = readStatus
        self.update = update
        refresh()
    }

    func refresh() {
        let status = readStatus()
        enabled = status == .enabled || status == .requiresApproval
        needsApproval = status == .requiresApproval
    }
    func setEnabled(_ value: Bool) {
        do {
            try update(value)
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

    var flags: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers & UInt32(controlKey) != 0 { flags.insert(.control) }
        if modifiers & UInt32(optionKey) != 0 { flags.insert(.option) }
        if modifiers & UInt32(shiftKey) != 0 { flags.insert(.shift) }
        if modifiers & UInt32(cmdKey) != 0 { flags.insert(.command) }
        return flags
    }

    @MainActor
    func apply(to item: NSMenuItem) {
        // Resolve the unmodified key using the keyboard layout, without posting the event.
        guard let key = CGKeyCode(exactly: code),
              let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true) else { return }
        event.flags = []
        item.keyEquivalent = NSEvent(cgEvent: event)?.charactersIgnoringModifiers ?? ""
        item.keyEquivalentModifierMask = flags
    }
}
