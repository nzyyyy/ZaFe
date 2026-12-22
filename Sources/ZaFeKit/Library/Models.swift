import AppKit
import CryptoKit
import Darwin
import Observation
import SwiftData

enum RecordKind: String, Codable, CaseIterable {
    case text, image, files, note

    var symbol: String {
        switch self {
        case .text: "doc.on.clipboard"
        case .image: "photo"
        case .files: "folder"
        case .note: "note.text"
        }
    }
    var label: String {
        switch self {
        case .text: "文字"
        case .image: "图片"
        case .files: "文件"
        case .note: "便签"
        }
    }
}

struct LibraryOptions: Equatable, Encodable {
    enum Source: String, Encodable { case all, clipboard, manual }
    var source: Source = .all
    var favoritesOnly = false
}

enum LibraryFilter: String, CaseIterable, Identifiable {
    case all, text, images, files, notes, favorites, trash
    var id: String { rawValue }
    var label: String {
        switch self {
        case .all: "全部"
        case .text: "文本"
        case .images: "图片"
        case .files: "文件"
        case .notes: "便签"
        case .favorites: "收藏"
        case .trash: "最近删除"
        }
    }
    var symbol: String {
        switch self {
        case .all: "square.stack.3d.up"
        case .text: "doc.text"
        case .images: "photo"
        case .files: "folder"
        case .notes: "note.text"
        case .favorites: "star"
        case .trash: "trash"
        }
    }
    var searchPrompt: String {
        switch self {
        case .all: "搜索全部记录"
        case .favorites: "搜索收藏"
        case .text: "搜索文本"
        case .images: "搜索图片名称、大小或图中文字"
        case .files: "搜索文件名或路径"
        case .notes: "搜索便签"
        case .trash: "搜索最近删除"
        }
    }

    static var quickFilters: [Self] { [.all, .text, .images, .files, .notes, .favorites] }
}

struct FileReference: Codable, Identifiable, Equatable {
    var id = UUID()
    var bookmark: Data
    var path: String
    var name: String
    var isDirectory: Bool

    static func checkReadable(_ url: URL) throws {
        // Opening without reading lets macOS request protected-folder access before sharing the URL.
        let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else {
            let code: CocoaError.Code = errno == EACCES || errno == EPERM ? .fileReadNoPermission : .fileReadUnknown
            throw CocoaError(code, userInfo: [NSFilePathErrorKey: url.path])
        }
        close(descriptor)
    }

    init(url: URL) throws {
        guard url.isFileURL else { throw LibraryError.invalidFile }
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        bookmark = try canonical.bookmarkData(options: [], includingResourceValuesForKeys: [.fileResourceIdentifierKey], relativeTo: nil)
        path = canonical.path
        name = canonical.lastPathComponent
        isDirectory = (try? canonical.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    func resolved() throws -> (url: URL, refreshed: Self?) {
        var stale = false
        let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale)
            .standardizedFileURL.resolvingSymlinksInPath()
        guard FileManager.default.fileExists(atPath: url.path) else { throw LibraryError.missingFile }
        let updated = stale || path != url.path ? try Self(url: url) : nil
        return (url, updated.map { value in
            var reference = value
            reference.id = id
            return reference
        })
    }
}

@Model
final class LibraryRecord {
    @Attribute(.unique) var id: UUID
    var kindRaw: String
    var isClipboard: Bool
    var title: String
    var body: String
    var noteDocumentData: Data?
    var referencesData: Data
    var imageName: String?
    var ocrText: String?
    var ocrLayout: Data?
    var ocrStateRaw: String?
    var ocrVersion: Int?
    var fingerprint: String?
    var byteCount: Int
    var createdAt: Date
    var touchedAt: Date
    var lastCopiedAt: Date?
    var isFavorite: Bool
    var deletedAt: Date?

    init(kind: RecordKind, isClipboard: Bool, title: String = "", body: String = "", references: [FileReference] = [],
         imageName: String? = nil, fingerprint: String? = nil, byteCount: Int = 0, now: Date = .now) throws {
        id = UUID()
        kindRaw = kind.rawValue
        self.isClipboard = isClipboard
        self.title = title
        self.body = body
        noteDocumentData = nil
        referencesData = try JSONEncoder().encode(references)
        self.imageName = imageName
        self.fingerprint = fingerprint
        self.byteCount = byteCount
        createdAt = now
        touchedAt = now
        lastCopiedAt = isClipboard ? now : nil
        isFavorite = false
    }

    var kind: RecordKind { RecordKind(rawValue: kindRaw) ?? .text }
    var references: [FileReference] { (try? JSONDecoder().decode([FileReference].self, from: referencesData)) ?? [] }
    var isProtected: Bool { !isClipboard || isFavorite }
    var displayTitle: String {
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return title }
        switch kind {
        case .text, .note: return body.split(whereSeparator: \.isNewline).first.map(String.init) ?? "新便签"
        case .image: return "图片"
        case .files:
            let files = references
            return files.count > 1 ? "\(files.first?.name ?? "文件") 等 \(files.count) 项" : files.first?.name ?? "文件"
        }
    }
    var subtitle: String {
        switch kind {
        case .text, .note:
            let content: String
            if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let newline = body.firstIndex(of: "\n") {
                    content = String(body[body.index(after: newline)...])
                } else {
                    content = ""
                }
            } else {
                content = body
            }
            return content.replacingOccurrences(of: "\n", with: " ")
        case .image: return ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
        case .files: return references.map(\.path).joined(separator: " · ")
        }
    }
    var deletionTitle: String { isProtected ? "移到最近删除" : "彻底删除" }
    func matches(_ query: String, filter: LibraryFilter, options: LibraryOptions = .init()) -> Bool {
        if filter == .trash {
            guard deletedAt != nil else { return false }
        } else {
            guard deletedAt == nil else { return false }
            if options.favoritesOnly && !isFavorite { return false }
            if options.source != .all && isClipboard != (options.source == .clipboard) { return false }
            switch filter {
            case .text: if kind != .text { return false }
            case .images: if kind != .image { return false }
            case .files: if kind != .files { return false }
            case .notes: if kind != .note { return false }
            case .favorites: if !isFavorite { return false }
            default: break
            }
        }
        return query.isEmpty || containsText(query.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func containsText(_ query: String) -> Bool {
        if query.isEmpty || title.localizedStandardContains(query) || body.localizedStandardContains(query) { return true }
        switch kind {
        case .image: return ocrText?.localizedStandardContains(query) == true || subtitle.localizedStandardContains(query)
        case .files: return references.contains { $0.name.localizedStandardContains(query) || $0.path.localizedStandardContains(query) }
        default: return false
        }
    }
}

struct LibraryNotice: Identifiable, Equatable {
    enum Surface: Hashable {
        case library, quick, settings, editor(UUID), desktop(UUID)

        @MainActor static func note(_ window: NSWindow?, id: UUID, origin: OperationOrigin) -> Self {
            if window is DesktopNotePanel { return .desktop(id) }
            if origin == .quickPanel { return .quick }
            if window?.delegate is AppController { return .editor(id) }
            return .library
        }
    }
    enum Level: Equatable { case success, warning, error }
    enum Action: Equatable {
        case retrySave
        case undoDelete(Set<UUID>, Date)
        case viewConflict(UUID)

        var title: String {
            switch self {
            case .retrySave: "重试保存"
            case .undoDelete: "撤销"
            case .viewConflict: "查看副本"
            case .relocate: "重新定位"
            }
        }
        case relocate(recordID: UUID, referenceID: UUID)
    }

    let id = UUID()
    let isDiskFailure: Bool
    let surface: Surface
    let recordID: UUID?
    let level: Level
    let message: String
    let action: Action?
}

struct FileReferenceError: LocalizedError {
    let referenceID: UUID
    let underlying: Error
    var errorDescription: String? { underlying.localizedDescription }
}

enum LibraryError: LocalizedError {
    case invalidFile, missingFile, missingImage, tooLarge, exceedsHistory, emptyClipboard, invalidImage, invalidNoteDocument, invalidRequest
    var errorDescription: String? {
        switch self {
        case .invalidFile: "无法添加这个文件。"
        case .missingFile: "找不到文件，请重新定位。"
        case .missingImage: "找不到已保存的图片。"
        case .tooLarge: "内容超过 20 MB，未自动保存。"
        case .exceedsHistory: "单条内容超过历史容量上限，未自动保存。"
        case .emptyClipboard: "剪贴板中没有可记录的内容。"
        case .invalidImage: "无法读取这张图片。"
        case .invalidNoteDocument: "无法读取便签内容。"
        case .invalidRequest: "操作参数无效。"
        }
    }
}

struct HistoryLimits {
    var days = 30
    var count = 1_000
    var bytes = 1_000_000_000
    static let maximumItemBytes = 20_000_000
    static let trashDays = 7
}

enum RetentionPolicy {
    static func removals(in records: [LibraryRecord], limits: HistoryLimits, now: Date, unfavoriting: Set<UUID> = []) -> Set<UUID> {
        var removed = Set(records.filter {
            $0.deletedAt.map { $0 <= now.addingTimeInterval(-Double(HistoryLimits.trashDays) * 86_400) } ?? false
        }.map(\.id))
        let history = records.filter {
            $0.deletedAt == nil && (!$0.isProtected || ($0.isClipboard && unfavoriting.contains($0.id)))
        }
            .sorted { $0.touchedAt == $1.touchedAt ? $0.id.uuidString < $1.id.uuidString : $0.touchedAt > $1.touchedAt }
        var count = 0
        var bytes = 0
        var capacityReached = false
        for record in history {
            if record.byteCount > limits.bytes {
                removed.insert(record.id)
                continue
            }
            if record.touchedAt <= now.addingTimeInterval(-Double(limits.days) * 86_400)
                || capacityReached || count >= limits.count || record.byteCount > limits.bytes - bytes {
                removed.insert(record.id)
                capacityReached = true
            } else {
                count += 1
                bytes += record.byteCount
            }
        }
        return removed
    }
}

struct TranslationEnginePreference: Codable, Identifiable, Equatable {
    let engine: TranslationEngine
    var enabled: Bool
    var configuration: ModelTranslationConfiguration? = nil

    var id: TranslationEngineID { configuration.map { .model($0.id) } ?? .builtIn(engine) }
    var title: String { configuration?.title ?? engine.title }
    var shortTitle: String { configuration?.title ?? engine.shortTitle }
}

struct ModelTranslationConfiguration: Codable, Identifiable, Equatable {
    var id = UUID()
    var name = ""
    var address = ""
    var model = ""
    var apiProtocol: ModelTranslationProtocol = .chatCompletions
    var legacyEndpoint: URL?

    var title: String { name.isEmpty ? model : name }
    var service: OnlineTranslationService? {
        OnlineTranslationService(baseURL: address, model: model, apiProtocol: apiProtocol,
                                 configurationID: id, legacyEndpoint: legacyEndpoint)
    }
}

enum DockMode: String, CaseIterable {
    case automatic, always, never

    var title: String {
        switch self {
        case .automatic: "自动"
        case .always: "始终显示"
        case .never: "始终隐藏"
        }
    }

    func showsIcon(hasWindow: Bool, hasMinimizedPreview: Bool) -> Bool {
        switch self {
        case .automatic: hasWindow || hasMinimizedPreview
        case .always: true
        case .never: false
        }
    }
}

@MainActor @Observable
final class AppSettings {
    private static let translationEntriesKey = "translationEngineEntries"
    @ObservationIgnored let defaults: UserDefaults
    var historyDays: Int { didSet { defaults.set(historyDays, forKey: "historyDays") } }
    var historyCount: Int { didSet { defaults.set(historyCount, forKey: "historyCount") } }
    var historyMegabytes: Int { didSet { defaults.set(historyMegabytes, forKey: "historyMegabytes") } }
    var hotKeyCode: UInt32 { didSet { defaults.set(Int(hotKeyCode), forKey: "hotKeyCode") } }
    var hotKeyModifiers: UInt32 { didSet { defaults.set(Int(hotKeyModifiers), forKey: "hotKeyModifiers") } }
    var hotKeyLabel: String { didSet { defaults.set(hotKeyLabel, forKey: "hotKeyLabel") } }
    var sidebarVisible: Bool { didSet { defaults.set(sidebarVisible, forKey: "sidebarVisible") } }
    var liquidGlassEnabled: Bool { didSet { defaults.set(liquidGlassEnabled, forKey: "liquidGlassEnabled") } }
    var workspaceTheme: WorkspaceTheme {
        didSet {
            defaults.set(workspaceTheme.mode.rawValue, forKey: "appearanceMode")
            defaults.set(workspaceTheme.preset.rawValue, forKey: "appearancePreset")
        }
    }
    var dockMode: DockMode { didSet { defaults.set(dockMode.rawValue, forKey: "dockMode") } }
    var automaticImageOCR: Bool { didSet { defaults.set(automaticImageOCR, forKey: "automaticImageOCR") } }
    var autoPinNotes: Bool { didSet { defaults.set(autoPinNotes, forKey: "autoPinNotes") } }
    var desktopFloatingBallEnabled: Bool { didSet { defaults.set(desktopFloatingBallEnabled, forKey: "desktopFloatingBallEnabled") } }
    var hasCompletedScreenshotSelection: Bool {
        get { defaults.bool(forKey: "hasCompletedScreenshotSelection") }
        set { defaults.set(newValue, forKey: "hasCompletedScreenshotSelection") }
    }
    var smartSelectionEnabled: Bool { didSet { defaults.set(smartSelectionEnabled, forKey: "smartSelectionEnabled") } }
    var translationTarget: String { didSet { defaults.set(translationTarget, forKey: "translationTarget") } }
    private(set) var translationEnginePreferences: [TranslationEnginePreference] {
        didSet { defaults.set(try? JSONEncoder().encode(translationEnginePreferences), forKey: Self.translationEntriesKey) }
    }
    var youdaoTranslationConfigured: Bool { didSet { defaults.set(youdaoTranslationConfigured, forKey: "youdaoTranslationConfigured") } }
    var deepLTranslationConfigured: Bool { didSet { defaults.set(deepLTranslationConfigured, forKey: "deepLTranslationConfigured") } }
    var youdaoUsesOfficialAPI: Bool { didSet { defaults.set(youdaoUsesOfficialAPI, forKey: "youdaoUsesOfficialAPI") } }
    var deepLUsesOfficialAPI: Bool { didSet { defaults.set(deepLUsesOfficialAPI, forKey: "deepLUsesOfficialAPI") } }
    private(set) var captureShortcuts: [UInt32: HotKeyCombination] {
        didSet { defaults.set(try? JSONEncoder().encode(captureShortcuts), forKey: "captureShortcuts") }
    }
    private var translationShortcuts: [UInt32: HotKeyCombination] {
        didSet { defaults.set(try? JSONEncoder().encode(translationShortcuts), forKey: "translationShortcuts") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        dockMode = defaults.string(forKey: "dockMode").flatMap(DockMode.init(rawValue:))
            ?? (defaults.object(forKey: "showInDock") as? Bool == true ? .always : .automatic)
        automaticImageOCR = defaults.object(forKey: "automaticImageOCR") as? Bool ?? false
        autoPinNotes = defaults.object(forKey: "autoPinNotes") as? Bool ?? true
        desktopFloatingBallEnabled = defaults.bool(forKey: "desktopFloatingBallEnabled")
        smartSelectionEnabled = defaults.object(forKey: "smartSelectionEnabled") as? Bool ?? true
        translationTarget = defaults.string(forKey: "translationTarget") ?? "auto"
        translationEnginePreferences = Self.loadTranslationEnginePreferences(defaults)
        youdaoTranslationConfigured = defaults.bool(forKey: "youdaoTranslationConfigured")
        deepLTranslationConfigured = defaults.bool(forKey: "deepLTranslationConfigured")
        youdaoUsesOfficialAPI = defaults.bool(forKey: "youdaoUsesOfficialAPI")
        deepLUsesOfficialAPI = defaults.bool(forKey: "deepLUsesOfficialAPI")
        historyDays = defaults.object(forKey: "historyDays").map { _ in min(3650, max(1, defaults.integer(forKey: "historyDays"))) } ?? 30
        historyCount = defaults.object(forKey: "historyCount").map { _ in min(100_000, max(1, defaults.integer(forKey: "historyCount"))) } ?? 1000
        historyMegabytes = defaults.object(forKey: "historyMegabytes").map { _ in min(100_000, max(1, defaults.integer(forKey: "historyMegabytes"))) } ?? 1000
        hotKeyCode = UInt32(clamping: defaults.object(forKey: "hotKeyCode") == nil ? 49 : defaults.integer(forKey: "hotKeyCode"))
        hotKeyModifiers = UInt32(clamping: defaults.object(forKey: "hotKeyModifiers") == nil ? 6144 : defaults.integer(forKey: "hotKeyModifiers"))
        hotKeyLabel = defaults.string(forKey: "hotKeyLabel") ?? "⌃⌥Space"
        sidebarVisible = defaults.object(forKey: "sidebarVisible") as? Bool
            ?? (defaults.string(forKey: "workspaceLayout") != "dual")
        liquidGlassEnabled = defaults.object(forKey: "liquidGlassEnabled") as? Bool ?? true
        workspaceTheme = WorkspaceTheme(preference: defaults.string(forKey: "appearanceMode")
            ?? defaults.string(forKey: "workspaceTheme"), preset: defaults.string(forKey: "appearancePreset"))
        captureShortcuts = defaults.data(forKey: "captureShortcuts")
            .flatMap { try? JSONDecoder().decode([UInt32: HotKeyCombination].self, from: $0) } ?? [:]
        translationShortcuts = defaults.data(forKey: "translationShortcuts")
            .flatMap { try? JSONDecoder().decode([UInt32: HotKeyCombination].self, from: $0) } ?? [:]
        if defaults.object(forKey: Self.translationEntriesKey) == nil {
            defaults.set(try? JSONEncoder().encode(translationEnginePreferences), forKey: Self.translationEntriesKey)
        }
    }
    var limits: HistoryLimits { HistoryLimits(days: historyDays, count: historyCount, bytes: historyMegabytes * 1_000_000) }

    var enabledTranslationEngines: [TranslationEngine] {
        enabledTranslationEntries.map(\.engine)
    }

    var enabledTranslationEntries: [TranslationEnginePreference] {
        translationEnginePreferences.filter(\.enabled)
    }

    var firstAvailableTranslationEntry: TranslationEnginePreference? {
        enabledTranslationEntries.first(where: isTranslationEngineAvailable)
    }

    var translationLanguagePreferences: TranslationLanguagePreferences {
        TranslationLanguages.systemPreferences()
    }

    func moveTranslationEngines(from source: IndexSet, to destination: Int) {
        let moving = source.map { translationEnginePreferences[$0] }
        var remaining = translationEnginePreferences.enumerated()
            .filter { !source.contains($0.offset) }
            .map(\.element)
        let insertion = destination - source.filter { $0 < destination }.count
        remaining.insert(contentsOf: moving, at: min(max(insertion, 0), remaining.count))
        translationEnginePreferences = remaining
    }

    private static func loadTranslationEnginePreferences(_ defaults: UserDefaults) -> [TranslationEnginePreference] {
        let decoder = JSONDecoder()
        let builtIns = TranslationEngine.allCases.filter { $0 != .online }
        let stored: [TranslationEnginePreference]
        if defaults.object(forKey: translationEntriesKey) != nil {
            stored = defaults.data(forKey: translationEntriesKey)
                .flatMap { try? decoder.decode([TranslationEnginePreference].self, from: $0) }
                ?? builtIns.map { TranslationEnginePreference(engine: $0, enabled: true) }
        } else {
            let legacyEngine = defaults.string(forKey: "translationEngine").flatMap(TranslationEngine.init(rawValue:))
            var legacyOrder = defaults.data(forKey: "translationEnginePreferences")
                .flatMap { try? decoder.decode([TranslationEnginePreference].self, from: $0) }
                ?? TranslationEngine.allCases.map { TranslationEnginePreference(engine: $0, enabled: $0 != .online || $0 == legacyEngine) }
            let model = (defaults.string(forKey: "translationModel") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let address = defaults.string(forKey: "translationBaseURL") ?? ""
            let legacyEndpoint = OnlineTranslationService.legacyChatEndpoint(for: address)
            if !legacyOrder.contains(where: { $0.engine == .online }) {
                legacyOrder.append(.init(engine: .online, enabled: false))
            }
            let configuration = legacyEndpoint.flatMap { endpoint -> ModelTranslationConfiguration? in
                guard !model.isEmpty else { return nil }
                let migratedAddress = OnlineTranslationService.endpoint(for: address, apiProtocol: .chatCompletions) == endpoint
                    ? address : endpoint.absoluteString
                return ModelTranslationConfiguration(address: migratedAddress, model: model, legacyEndpoint: endpoint)
            }
            stored = legacyOrder.map { entry in
                guard entry.engine == .online else { return entry }
                return TranslationEnginePreference(engine: .online, enabled: entry.enabled, configuration: configuration)
            }
        }
        var seen: Set<TranslationEngineID> = []
        var preferences = stored.filter { ($0.engine == .online) == ($0.configuration != nil) && seen.insert($0.id).inserted }
        for engine in builtIns where !seen.contains(.builtIn(engine)) {
            preferences.append(TranslationEnginePreference(engine: engine, enabled: false))
        }
        return preferences
    }

    func setTranslationEntry(_ id: TranslationEngineID, enabled: Bool) {
        guard let index = translationEnginePreferences.firstIndex(where: { $0.id == id }) else { return }
        translationEnginePreferences[index].enabled = enabled
    }

    func saveTranslationModel(_ draft: ModelTranslationConfiguration, key: String,
                              saveKey: (String, String) throws -> Void = TranslationKeychain.save(_:account:)) throws -> Bool {
        let index = translationEnginePreferences.firstIndex { $0.id == .model(draft.id) }
        let previous = index.flatMap { translationEnginePreferences[$0].configuration?.service }
        var configuration = draft
        configuration.address = draft.address.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.model = draft.model.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        configuration.legacyEndpoint = nil
        guard let service = configuration.service, let account = service.keychainAccount else {
            throw OnlineTranslationError.invalidModelConfiguration
        }
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.rangeOfCharacter(from: .newlines) == nil else { throw OnlineTranslationError.invalidAPIKey }
        if key.isEmpty {
            guard let previous, previous.keychainAccount == account else { throw OnlineTranslationError.missingKey }
            _ = try previous.readKey()
            configuration.legacyEndpoint = previous.legacyEndpoint
        } else {
            try saveKey(key, account)
        }

        if let index {
            translationEnginePreferences[index].configuration = configuration
        } else {
            translationEnginePreferences.append(.init(engine: .online, enabled: true, configuration: configuration))
        }
        if let previousAccount = previous?.keychainAccount, previousAccount != account {
            try? TranslationKeychain.delete(account: previousAccount)
        }
        return !key.isEmpty || previous?.model != service.model
    }

    func deleteTranslationModel(_ id: UUID) throws {
        guard let index = translationEnginePreferences.firstIndex(where: { $0.id == .model(id) }) else { return }
        if let account = translationEnginePreferences[index].configuration?.service?.keychainAccount {
            try TranslationKeychain.delete(account: account)
        }
        translationEnginePreferences.remove(at: index)
    }

    func remoteTranslationService(for entry: TranslationEnginePreference) -> RemoteTranslationService? {
        switch entry.engine {
        case .apple: nil
        case .online: entry.configuration?.service.map(RemoteTranslationService.model)
        case .youdao: .youdao(useOfficialAPI: youdaoUsesOfficialAPI)
        case .deepL: .deepL(useOfficialAPI: deepLUsesOfficialAPI)
        }
    }

    func isTranslationEngineAvailable(_ entry: TranslationEnginePreference) -> Bool {
        switch entry.engine {
        case .apple: true
        case .online: entry.configuration?.service != nil
        case .youdao: !youdaoUsesOfficialAPI || youdaoTranslationConfigured
        case .deepL: !deepLUsesOfficialAPI || deepLTranslationConfigured
        }
    }

    func shortcut(for action: HotKeyAction) -> HotKeyCombination {
        if action == .quickPanel { return HotKeyCombination(code: hotKeyCode, modifiers: hotKeyModifiers, label: hotKeyLabel) }
        if HotKeyAction.translationActions.contains(action) { return translationShortcuts[action.rawValue] ?? action.defaultShortcut }
        return captureShortcuts[action.rawValue] ?? action.defaultShortcut
    }

    func setShortcut(_ shortcut: HotKeyCombination, for action: HotKeyAction) {
        if action == .quickPanel {
            hotKeyCode = shortcut.code
            hotKeyModifiers = shortcut.modifiers
            hotKeyLabel = shortcut.label
        } else if HotKeyAction.translationActions.contains(action) {
            translationShortcuts[action.rawValue] = shortcut
        } else {
            captureShortcuts[action.rawValue] = shortcut
        }
    }
}
