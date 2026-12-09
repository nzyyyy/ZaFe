import AppKit
import ApplicationServices
import AVFoundation
import Observation
import SwiftUI
import Translation

@MainActor @Observable
final class TranslationController: NSObject, NSWindowDelegate {
    private static let normalPanelHeight: CGFloat = 400
    private static let minimumPanelHeight: CGFloat = 380
    private static let maximumPanelHeight: CGFloat = 760
    let model: TranslationModel
    let settings: AppSettings
    private(set) var issue: Issue?
    private var collapsedRuns: [TranslationEngineID: UUID] = [:]
    var isPinned = false
    @ObservationIgnored private let clipboard: ClipboardMonitor
    @ObservationIgnored private var panel: QuickPanel?
    @ObservationIgnored private var isDismissing = false
    @ObservationIgnored private var returnApplication: NSRunningApplication?
    @ObservationIgnored private weak var returnWindow: NSWindow?
    @ObservationIgnored private weak var returnResponder: NSResponder?
    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    @ObservationIgnored private var speech: AVSpeechSynthesizer?
    @ObservationIgnored private var resizeTask: Task<Void, Never>?
    @ObservationIgnored private var hasPresented = false

    enum Issue {
        case clipboardEmpty, clipboardDenied, accessibility, selectionUnavailable
    }

    init(settings: AppSettings, clipboard: ClipboardMonitor, model: TranslationModel = TranslationModel()) {
        self.settings = settings
        self.clipboard = clipboard
        self.model = model
    }

    var isKey: Bool { panel?.isKeyWindow == true }

    func open(_ origin: TranslationOrigin, from application: NSRunningApplication?, menuAnchor: CGRect?) {
        selectionTask?.cancel()
        selectionTask = nil
        if panel?.isVisible != true {
            returnWindow = NSApp.keyWindow
            returnResponder = returnWindow?.firstResponder
            returnApplication = application
        } else if let application, application.processIdentifier != returnApplication?.processIdentifier {
            returnWindow = nil
            returnResponder = nil
            returnApplication = application
        }
        let pointer = NSEvent.mouseLocation
        switch origin {
        case .input:
            present(origin, menuAnchor: menuAnchor, pointer: pointer)
        case .clipboard:
            do {
                let text = try clipboard.readTranslationText() ?? ""
                let empty = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                present(origin, text: empty ? "" : text, issue: empty ? .clipboardEmpty : nil, menuAnchor: menuAnchor, pointer: pointer)
            } catch {
                present(origin, issue: .clipboardDenied, menuAnchor: menuAnchor, pointer: pointer)
            }
        case .selection:
            guard AXIsProcessTrusted() else {
                present(origin, issue: .accessibility, pointer: pointer)
                return
            }
            guard let application, !application.isTerminated else {
                present(origin, issue: .selectionUnavailable, pointer: pointer)
                return
            }
            // Stop the previous translation while the source application answers Accessibility requests.
            model.reset()
            let pid = application.processIdentifier
            selectionTask = Task.detached(priority: .userInitiated) { [weak self] in
                guard !Task.isCancelled else { return }
                let selection = TranslationSelection.read(pid: pid)
                await self?.showSelection(selection, from: pid, pointer: pointer)
            }
        }
    }

    private func showSelection(_ selection: TranslationSelection?, from pid: pid_t, pointer: CGPoint) {
        guard !Task.isCancelled else { return }
        selectionTask = nil
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
        guard let selection else {
            present(.selection, issue: .selectionUnavailable, pointer: pointer)
            return
        }
        let bounds = selection.bounds.flatMap { bounds in
            NSScreen.screens.first.map {
                CGRect(x: bounds.minX, y: $0.frame.maxY - bounds.maxY, width: bounds.width, height: bounds.height)
            }
        }
        present(.selection, text: selection.text, selection: bounds, pointer: pointer)
    }

    func openInputFromNotice() {
        let pointer = NSEvent.mouseLocation
        present(.input, pointer: pointer, keepPosition: true)
    }

    func translate(_ id: TranslationEngineID) {
        guard let entry = settings.enabledTranslationEntries.first(where: { $0.id == id }) else { return }
        model.translate(id, service: settings.remoteTranslationService(for: entry))
    }

    func isExpanded(_ run: TranslationRun) -> Bool { collapsedRuns[run.id] != run.job.id }

    func toggleEngine(_ entry: TranslationEnginePreference) {
        guard model.canTranslate, settings.isTranslationEngineAvailable(entry) else { return }
        if let run = model.run(for: entry.id) {
            collapsedRuns[run.id] = isExpanded(run) ? run.job.id : nil
        } else {
            translate(entry.id)
        }
    }

    func submit() {
        guard let entry = settings.firstAvailableTranslationEntry else { return }
        translate(entry.id)
    }

    func setEntry(_ id: TranslationEngineID, enabled: Bool) {
        settings.setTranslationEntry(id, enabled: enabled)
        if !enabled { model.invalidate(id) }
    }

    func saveModel(_ configuration: ModelTranslationConfiguration, key: String) throws {
        if try settings.saveTranslationModel(configuration, key: key) {
            model.invalidate(.model(configuration.id))
        }
    }

    func deleteModel(_ id: UUID) throws {
        try settings.deleteTranslationModel(id)
        model.invalidate(.model(id))
    }

    func copy(_ engine: TranslationEngineID) { model.copy(engine, using: clipboard) }

    func lookUp(_ word: String, engine: TranslationEngineID) {
        model.text = word
        translate(engine)
    }

    func pronounce(_ word: String, language: String) {
        guard let voice = AVSpeechSynthesisVoice(language: language) else { return }
        let synthesizer = speech ?? AVSpeechSynthesizer()
        speech = synthesizer
        synthesizer.stopSpeaking(at: .immediate)
        let utterance = AVSpeechUtterance(string: word)
        utterance.voice = voice
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        speech?.stopSpeaking(at: .immediate)
    }

    func updatePanelHeight(contentHeight: CGFloat, viewportHeight: CGFloat) {
        guard contentHeight > 0, viewportHeight > 0 else { return }
        resizeTask?.cancel()
        let delta = contentHeight - viewportHeight
        guard abs(delta) > 1 else { return }
        resizeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            self?.applyPanelHeight(delta: delta)
            self?.resizeTask = nil
        }
    }

    private func applyPanelHeight(delta: CGFloat) {
        guard let panel, panel.isVisible, let screen = panel.screen else { return }
        let available = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let minimum = min(Self.minimumPanelHeight, available.height)
        let maximum = min(Self.maximumPanelHeight, available.height)
        let target = min(max(panel.frame.height + delta, minimum), maximum)
        guard abs(target - panel.frame.height) > 1 else { return }
        let frame = Self.frame(for: panel.frame, visible: screen.visibleFrame, height: target)
        panel.setFrame(frame, display: true)
    }

    func stop() {
        dismiss(returnFocus: false)
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    func dismiss(returnFocus: Bool = true) {
        guard !isDismissing else { return }
        isDismissing = true
        defer { isDismissing = false }
        speech?.stopSpeaking(at: .immediate)
        resizeTask?.cancel()
        resizeTask = nil
        selectionTask?.cancel()
        selectionTask = nil
        let wasKey = panel?.isKeyWindow == true
        let sourceApplication = returnApplication
        let sourceWindow = returnWindow
        let sourceResponder = returnResponder
        returnApplication = nil
        returnWindow = nil
        returnResponder = nil
        issue = nil
        panel?.orderOut(nil)
        guard returnFocus, wasKey else { return }
        let frontmostPID = NSWorkspace.shared.frontmostApplication?.processIdentifier
        if let sourceApplication, !sourceApplication.isTerminated {
            if frontmostPID == ProcessInfo.processInfo.processIdentifier { sourceApplication.activate() }
        } else if frontmostPID == ProcessInfo.processInfo.processIdentifier, let sourceWindow, sourceWindow.isVisible {
            sourceWindow.makeKey()
            if let sourceResponder { sourceWindow.makeFirstResponder(sourceResponder) }
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        guard let panel, notification.object as? NSWindow === panel,
              panel.isVisible, !isPinned, panel.attachedSheet == nil else { return }
        dismiss(returnFocus: false)
    }

    private func present(_ origin: TranslationOrigin, text: String = "", issue: Issue? = nil,
                         menuAnchor: CGRect? = nil, selection: CGRect? = nil, pointer: CGPoint, keepPosition: Bool = false) {
        resizeTask?.cancel()
        resizeTask = nil
        self.issue = issue
        if origin == .input, hasPresented {
            model.resume(preferences: settings.translationLanguagePreferences)
        } else {
            collapsedRuns.removeAll()
            model.begin(origin, text: text, target: .init(storageValue: settings.translationTarget),
                        preferences: settings.translationLanguagePreferences)
        }
        hasPresented = true
        if panel == nil {
            let window = QuickPanel(contentRect: NSRect(x: 0, y: 0, width: 460, height: Self.normalPanelHeight),
                                    styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "ZaFe 翻译"
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.isOpaque = false
            window.backgroundColor = .clear
            window.isFloatingPanel = true
            window.level = .floating
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.isMovableByWindowBackground = true
            window.hidesOnDeactivate = false
            window.isReleasedWhenClosed = false
            window.delegate = self
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
            let container = NSView(frame: window.contentView?.bounds ?? .zero)
            // 与快捷面板一致：裁掉玻璃边缘的高光边。
            container.wantsLayer = true
            container.layer?.cornerRadius = QuickPanel.cornerRadius
            container.layer?.masksToBounds = true
            let glass = NSGlassEffectView(frame: container.bounds)
            // 与快捷面板一致：玻璃承担背景，内容作为玻璃的 contentView。
            glass.style = .clear
            glass.cornerRadius = QuickPanel.cornerRadius
            glass.autoresizingMask = [.width, .height]
            let content = NSHostingView(rootView: TranslationPanelView(controller: self))
            content.safeAreaRegions = []
            content.frame = glass.bounds
            content.autoresizingMask = [.width, .height]
            glass.contentView = content
            container.addSubview(glass)
            window.contentView = container
            panel = window
        }
        guard let panel else { return }
        let anchor = selection ?? menuAnchor
        let point = keepPosition ? CGPoint(x: panel.frame.midX, y: panel.frame.maxY) : anchor.map { CGPoint(x: $0.midX, y: $0.midY) } ?? pointer
        let screen = NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        if let screen {
            let compact = issue == .accessibility || issue == .selectionUnavailable
            panel.setFrame(Self.frame(in: screen.visibleFrame, anchor: keepPosition ? CGRect(origin: point, size: .zero) : anchor,
                                      pointer: point, compact: compact), display: true)
        } else { panel.center() }
        panel.makeKeyAndOrderFront(nil)
        panel.orderFrontRegardless()
        panel.makeFirstResponder(nil)
    }

    static func frame(in visible: CGRect, anchor: CGRect?, pointer: CGPoint, compact: Bool) -> CGRect {
        let available = visible.insetBy(dx: 8, dy: 8)
        let width = min(compact ? 334 : 460, available.width)
        let height = min(compact ? 150 : normalPanelHeight, available.height)
        let x = (anchor?.midX ?? pointer.x) - width / 2
        let below = (anchor?.minY ?? pointer.y) - height - 8
        let y = anchor.flatMap { below < available.minY ? $0.maxY + 8 : nil } ?? below
        return CGRect(x: min(max(x, available.minX), available.maxX - width),
                      y: min(max(y, available.minY), available.maxY - height), width: width, height: height)
    }

    static func frame(for current: CGRect, visible: CGRect, height: CGFloat) -> CGRect {
        let available = visible.insetBy(dx: 8, dy: 8)
        let height = min(max(height, 0), available.height)
        var frame = current
        frame.size.height = height
        frame.origin.y = current.maxY - height
        if frame.minY < available.minY { frame.origin.y = available.minY }
        if frame.maxY > available.maxY { frame.origin.y = available.maxY - height }
        return frame
    }

    static func openAccessibilitySettings() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!)
    }
}

private struct TranslationSelection: Sendable {
    let text: String
    let bounds: CGRect?

    static func read(pid: pid_t) -> Self? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let focused = attribute(kAXFocusedUIElementAttribute, of: app),
              CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
        let element = focused as! AXUIElement
        AXUIElementSetMessagingTimeout(element, 0.2)
        guard attribute(kAXSubroleAttribute, of: element) as? String != (kAXSecureTextFieldSubrole as String),
              let text = attribute(kAXSelectedTextAttribute, of: element) as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }

        var bounds: CGRect?
        if let range = attribute(kAXSelectedTextRangeAttribute, of: element), CFGetTypeID(range) == AXValueGetTypeID() {
            var value: CFTypeRef?
            let status = AXUIElementCopyParameterizedAttributeValue(element, kAXBoundsForRangeParameterizedAttribute as CFString, range, &value)
            if status == .success, let value, CFGetTypeID(value) == AXValueGetTypeID() {
                var frame = CGRect.zero
                if AXValueGetValue(value as! AXValue, .cgRect, &frame), !frame.isEmpty,
                   [frame.minX, frame.minY, frame.width, frame.height].allSatisfy(\.isFinite) {
                    bounds = frame
                }
            }
        }
        return Self(text: text, bounds: bounds)
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
    }
}

private struct EngineLayoutPreference: PreferenceKey, Equatable {
    var contentHeight: CGFloat = 0
    var viewportHeight: CGFloat = 0

    static let defaultValue = EngineLayoutPreference()

    static func reduce(value: inout EngineLayoutPreference, nextValue: () -> EngineLayoutPreference) {
        let next = nextValue()
        value.contentHeight = max(value.contentHeight, next.contentHeight)
        value.viewportHeight = max(value.viewportHeight, next.viewportHeight)
    }
}

private struct TranslationPanelView: View {
    let controller: TranslationController
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var inputFocused = false
    @State private var languages: [Locale.Language] = []
    @State private var showEngineSettings = false

    private var entries: [TranslationEnginePreference] { controller.settings.enabledTranslationEntries }
    private var enabledEngines: [TranslationEngine] { controller.settings.enabledTranslationEngines }

    var body: some View {
        @Bindable var model = controller.model
        VStack(spacing: 0) {
            header
            Divider()
            switch controller.issue {
            case .accessibility:
                notice("允许 ZaFe 读取选中的文字", "划词翻译需要 macOS 辅助功能授权。", "打开系统设置") {
                    controller.dismiss(returnFocus: false)
                    TranslationController.openAccessibilitySettings()
                }
            case .selectionUnavailable:
                notice("没有读到选中的文字", "在原应用按 ⌘C 后，使用剪贴板翻译。", "打开输入翻译", action: controller.openInputFromNotice)
            default:
                editor
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .environment(\.quickPanelHover, true)
        .background(Color(nsColor: .windowBackgroundColor).opacity(reduceTransparency ? 1 : controller.settings.quickPanelScrimOpacity))
        .clipShape(RoundedRectangle(cornerRadius: QuickPanel.cornerRadius))
        .background {
            if let run = model.run(for: .builtIn(.apple)), run.isRunning {
                Color.clear
                    .translationTask(source: run.job.source, target: run.job.target,
                                     action: Self.translate(run.job, model: model))
                    .id(run.job.id)
                    .accessibilityHidden(true)
            }
        }
        .task { languages = await TranslationLanguages.supported() }
        .onChange(of: model.runs) { controller.stopSpeaking() }
        .sheet(isPresented: $showEngineSettings) { TranslationEngineSettings(controller: controller) }
    }

    private nonisolated static func translate(_ job: TranslationJob, model: TranslationModel) -> @Sendable (TranslationSession) async -> Void {
        { session in
            guard !Task.isCancelled, await model.run(for: job.engineID)?.job == job else { return }
            do {
                let response = try await session.translate(job.text)
                await model.complete(job, output: TranslationOutput(text: response.targetText))
            } catch {
                await model.fail(job, error: error)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "square.stack.3d.up").font(.system(size: 17, weight: .medium)).accessibilityHidden(true)
            Text("ZaFe").font(.system(size: 15, weight: .semibold)).accessibilityHidden(true)
            Divider().frame(height: 16)
            Text("翻译").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
            Spacer()
            if controller.issue != .accessibility && controller.issue != .selectionUnavailable {
                Text(entries.isEmpty ? "未启用引擎" : "\(entries.count) 个引擎")
                    .font(.caption).foregroundStyle(.secondary)
                Button("管理翻译引擎", systemImage: "slider.horizontal.3") { showEngineSettings = true }
                    .labelStyle(.iconOnly)
                    .help("管理翻译引擎")
                    .accessibilityLabel("管理翻译引擎")
                    .modifier(PanelHover())
            }
            Button { controller.isPinned.toggle() } label: {
                Image(systemName: controller.isPinned ? "pin.fill" : "pin")
                    .foregroundStyle(controller.isPinned ? .primary : .secondary)
            }
            .help(controller.isPinned ? "取消置顶" : "置于前台")
            .accessibilityLabel(controller.isPinned ? "取消置顶翻译面板" : "置于前台")
            .modifier(PanelHover())
            Button("关闭翻译", systemImage: "xmark") { controller.dismiss() }
                .labelStyle(.iconOnly).help("关闭翻译 Esc").modifier(PanelHover())
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 16)
        .frame(height: 45)
    }

    private var editor: some View {
        @Bindable var model = controller.model
        return VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                Text(model.origin.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                TranslationSourceEditor(text: $model.text, focused: $inputFocused, entryID: model.entryID,
                                        focusOnOpen: model.focusOnOpen, label: model.origin.label)
                    .frame(height: 85)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(inputFocused ? Color.accentColor : .clear).allowsHitTesting(false) }
                    .padding(.top, 5)
                HStack(spacing: 10) {
                    Picker("源语言", selection: $model.source) {
                        Text(model.detectedSource.map { "自动 · \(TranslationLanguages.label($0))" } ?? "自动识别")
                            .tag(nil as Locale.Language?)
                        ForEach(TranslationLanguages.options(
                            TranslationLanguages.choices(for: enabledEngines, system: languages, isTarget: false),
                            including: model.source), id: \.self) { language in
                            Text(TranslationLanguages.label(language)).tag(Optional(language))
                        }
                    }.labelsHidden().accessibilityLabel("源语言")
                    Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                    TranslationTargetPicker(target: Binding(get: { model.target.storageValue },
                                                            set: { model.target = .init(storageValue: $0) }),
                                            languages: TranslationLanguages.choices(for: enabledEngines, system: languages),
                                            resolved: model.target == .automatic ? model.resolvedTarget : nil)
                    Spacer(minLength: 0)
                }.pickerStyle(.menu).padding(.top, 10)
                if let message = clipboardMessage {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                        .padding(.top, 8)
                }
                Divider().padding(.vertical, 8)
                engineList
            }
            .padding(.horizontal, 16).padding(.top, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var clipboardMessage: String? {
        guard controller.model.text.isEmpty else { return nil }
        switch controller.issue {
        case .clipboardDenied: return "剪贴板读取被拒绝。可按 ⌘V 手动粘贴。"
        case .clipboardEmpty: return "没有可读的剪贴板文本。可按 ⌘V 或直接输入。"
        default: return nil
        }
    }

    private var engineList: some View {
        ScrollView {
            VStack(spacing: 8) {
                if entries.isEmpty {
                    HStack(spacing: 8) {
                        Text("未启用翻译引擎").font(.callout).foregroundStyle(.secondary)
                        Button("管理…") { showEngineSettings = true }.controlSize(.small)
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 8)
                } else {
                    ForEach(entries) { entry in
                        let run = controller.model.run(for: entry.id)
                        TranslationEngineCard(
                            engine: entry.engine,
                            title: entry.title,
                            run: run,
                            expanded: run.map(controller.isExpanded) == true,
                            protocolName: entry.configuration?.apiProtocol.title,
                            available: controller.settings.isTranslationEngineAvailable(entry),
                            canTranslate: controller.model.canTranslate,
                            copied: controller.model.copiedEngines.contains(entry.id),
                            copyError: controller.model.copyErrors[entry.id],
                            toggle: { controller.toggleEngine(entry) },
                            copy: { controller.copy(entry.id) },
                            retry: { controller.translate(entry.id) },
                            pronounce: controller.pronounce,
                            lookUp: { controller.lookUp($0, engine: entry.id) }
                        )
                    }
                }
            }
            .padding(.vertical, 4)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .allowsHitTesting(false)
                        .preference(
                            key: EngineLayoutPreference.self,
                            value: EngineLayoutPreference(contentHeight: proxy.size.height, viewportHeight: 0)
                        )
                }
            }
        }
        .scrollIndicators(.never, axes: .vertical)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .allowsHitTesting(false)
                    .preference(
                        key: EngineLayoutPreference.self,
                        value: EngineLayoutPreference(contentHeight: 0, viewportHeight: proxy.size.height)
                    )
            }
        }
        .onPreferenceChange(EngineLayoutPreference.self) { layout in
            controller.updatePanelHeight(contentHeight: layout.contentHeight, viewportHeight: layout.viewportHeight)
        }
        .clipped()
    }

    private var footer: some View {
        let model = controller.model
        let runs = entries.compactMap { model.run(for: $0.id) }
        let running = runs.filter(\.isRunning).count
        let first = controller.settings.firstAvailableTranslationEntry
        let successes = runs.filter { $0.output != nil }.count
        let failures = runs.filter { $0.failure != nil }.count
        return VStack(spacing: 0) {
            Divider()
            HStack {
                if running > 0 {
                    Label("正在翻译 \(running) 个引擎…", systemImage: "network").foregroundStyle(.secondary)
                } else if first == nil {
                    Text(entries.isEmpty ? "未启用翻译引擎" : "没有可用的翻译引擎").foregroundStyle(.secondary)
                } else if runs.isEmpty {
                    Text("⌘↩ 用 \(first?.shortTitle ?? "") 翻译").foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if failures > 0 {
                    Text("\(successes) 个结果 · \(failures) 个失败").foregroundStyle(.secondary)
                } else {
                    Text("\(successes) 个结果").foregroundStyle(.secondary)
                }
                Spacer()
                Button(first.map { "用 \($0.title) 翻译" } ?? "翻译") { controller.submit() }
                    .controlSize(.small)
                    .lineLimit(1)
                    .disabled(!model.canTranslate || first == nil || (first.map { model.isRunning($0.id) } ?? false))
                    .help(first.map { "用 \($0.title) 翻译（⌘↩）" } ?? "未启用翻译引擎")
            }.font(.caption).padding(.horizontal, 16).frame(height: 42)
        }
    }

    private func notice(_ title: String, _ detail: String, _ button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
            HStack { Spacer(); Button(button, action: action).controlSize(.small) }
        }.padding(.horizontal, 16).padding(.top, 12)
    }
}

private struct TranslationEngineCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let engine: TranslationEngine
    let title: String
    let run: TranslationRun?
    let expanded: Bool
    let protocolName: String?
    let available: Bool
    let canTranslate: Bool
    let copied: Bool
    let copyError: String?
    let toggle: () -> Void
    let copy: () -> Void
    let retry: () -> Void
    let pronounce: (String, String) -> Void
    let lookUp: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            Button(action: toggle) {
                HStack(spacing: 10) {
                    icon
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        if let protocolName, available {
                            Text(protocolName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        } else if !available {
                            Text("未配置").font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 6)
                    status
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded ? 90 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expanded)
                }
                .padding(.horizontal, 12)
                .frame(height: 44)
                .contentShape(Rectangle())
                .modifier(PanelHover())
            }
            .buttonStyle(.plain)
            .disabled(!canTranslate || !available)
            .accessibilityLabel(run == nil ? "使用\(title)翻译" : "\(expanded ? "收起" : "展开") \(title)")
            .accessibilityValue(protocolName.map { "\($0)，\(statusText)" } ?? statusText)

            if expanded, let run {
                content(for: run)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(.quaternary).allowsHitTesting(false) }
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private var icon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.14))
            Image(systemName: engine.symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(tint)
        }.frame(width: 24, height: 24)
    }

    private var tint: Color {
        switch engine {
        case .apple: .primary
        case .online: .green
        case .youdao: .red
        case .deepL: .blue
        }
    }

    @ViewBuilder private var status: some View {
        if run?.isRunning == true {
            ProgressView().controlSize(.mini)
        } else if run?.output != nil {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 13)).foregroundStyle(.green)
        } else if run?.failure != nil {
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 13)).foregroundStyle(.orange)
        }
    }

    private var statusText: String {
        if !available { return "未配置" }
        guard let run else { return "待翻译" }
        switch run.state {
        case .running: return "正在翻译"
        case .success: return "已完成"
        case .failure: return "失败"
        }
    }

    private func content(for run: TranslationRun) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(contentLabel(for: run)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let output = run.output {
                    Button(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc", action: copy)
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .help(copied ? "已复制" : "复制\(output.label)")
                        .accessibilityLabel(copied ? "已复制" : "复制\(output.label)")
                }
                Button("重新翻译", systemImage: "arrow.clockwise", action: retry)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .help("重新翻译")
                    .accessibilityLabel("重新翻译 \(title)")
                    .disabled(run.isRunning)
            }
            if let copyError {
                Text(copyError).font(.callout).foregroundStyle(.secondary)
            }
            switch run.state {
            case .running:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(engine == .youdao ? "正在查询…" : "正在翻译…")
                }.font(.callout)
            case .success(let output):
                if let dictionary = output.dictionary {
                    TranslationDictionaryView(entry: dictionary, pronounce: pronounce, lookUp: lookUp, plain: true)
                } else {
                    Text(output.text).font(.system(size: 16, weight: .medium)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityLabel("\(output.label)，\(output.text)")
                }
            case .failure(let message):
                Text(message).font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func contentLabel(for run: TranslationRun) -> String {
        switch run.state {
        case .running: return engine == .youdao ? "查询中" : "翻译中"
        case .success(let output): return output.label
        case .failure: return "错误"
        }
    }
}
