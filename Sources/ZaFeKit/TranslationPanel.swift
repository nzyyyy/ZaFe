import AppKit
import ApplicationServices
import AVFoundation
import Observation
import SwiftUI
import Translation

@MainActor @Observable
final class TranslationController {
    private static let normalPanelHeight: CGFloat = 346
    private static let dictionaryPanelHeight: CGFloat = 510
    let model = TranslationModel()
    let settings: AppSettings
    private(set) var issue: Issue?
    @ObservationIgnored private let clipboard: ClipboardMonitor
    @ObservationIgnored private var panel: QuickPanel?
    @ObservationIgnored private var returnApplication: NSRunningApplication?
    @ObservationIgnored private weak var returnWindow: NSWindow?
    @ObservationIgnored private weak var returnResponder: NSResponder?
    @ObservationIgnored private var selectionTask: Task<Void, Never>?
    @ObservationIgnored private var speech: AVSpeechSynthesizer?

    enum Issue {
        case clipboardEmpty, clipboardDenied, accessibility, selectionUnavailable
    }

    init(settings: AppSettings, clipboard: ClipboardMonitor) {
        self.settings = settings
        self.clipboard = clipboard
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

    func submit() { model.submit(onlineService: settings.remoteTranslationService(for: model.engine)) }
    func copy() { model.copy(using: clipboard) }

    func lookUp(_ word: String) {
        model.text = word
        submit()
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

    func resultDidChange(_ result: TranslationOutput?) {
        speech?.stopSpeaking(at: .immediate)
        guard let result, let panel, panel.isVisible, let screen = panel.screen else { return }
        let frame = Self.resultFrame(for: panel.frame, visible: screen.visibleFrame, dictionary: result.dictionary != nil)
        if frame != panel.frame { panel.setFrame(frame, display: true) }
    }

    func stop() {
        dismiss(returnFocus: false)
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }

    func dismiss(returnFocus: Bool = true) {
        speech?.stopSpeaking(at: .immediate)
        selectionTask?.cancel()
        selectionTask = nil
        let wasKey = panel?.isKeyWindow == true
        let sourceApplication = returnApplication
        let sourceWindow = returnWindow
        let sourceResponder = returnResponder
        returnApplication = nil
        returnWindow = nil
        returnResponder = nil
        model.reset()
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

    private func present(_ origin: TranslationOrigin, text: String = "", issue: Issue? = nil,
                         menuAnchor: CGRect? = nil, selection: CGRect? = nil, pointer: CGPoint, keepPosition: Bool = false) {
        self.issue = issue
        let engine: TranslationEngine = settings.isTranslationEngineAvailable(settings.translationEngine) ? settings.translationEngine : .apple
        model.begin(origin, text: text, target: .init(identifier: settings.translationTarget), engine: engine)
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
            for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { window.standardWindowButton(button)?.isHidden = true }
            let container = NSView(frame: window.contentView?.bounds ?? .zero)
            let glass = NSGlassEffectView(frame: container.bounds)
            glass.style = .clear
            glass.cornerRadius = QuickPanel.cornerRadius
            glass.autoresizingMask = [.width, .height]
            let content = NSHostingView(rootView: TranslationPanelView(controller: self))
            content.safeAreaRegions = []
            content.frame = container.bounds
            content.autoresizingMask = [.width, .height]
            container.addSubview(glass)
            container.addSubview(content)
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

    static func resultFrame(for current: CGRect, visible: CGRect, dictionary: Bool) -> CGRect {
        let available = visible.insetBy(dx: 8, dy: 8)
        let height = min(dictionary ? dictionaryPanelHeight : normalPanelHeight, available.height)
        let y = min(max(current.maxY - height, available.minY), available.maxY - height)
        return CGRect(x: current.minX, y: y, width: current.width, height: height)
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

private struct TranslationPanelView: View {
    let controller: TranslationController
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var inputFocused = false
    @State private var languages: [Locale.Language] = []
    @State private var showEngineSettings = false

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
        .background(Color(nsColor: .windowBackgroundColor).opacity(reduceTransparency ? 1 : 1 - controller.settings.quickPanelTransparency))
        .clipShape(RoundedRectangle(cornerRadius: QuickPanel.cornerRadius))
        .background {
            if let job = model.job, job.engine == .apple {
                Color.clear
                    .translationTask(source: job.source, target: job.target, action: Self.translate(job, model: model))
                    .id(job.id)
                    .accessibilityHidden(true)
            }
        }
        .task { languages = await TranslationLanguages.supported() }
        .onChange(of: model.result) { _, result in controller.resultDidChange(result) }
        .sheet(isPresented: $showEngineSettings) { TranslationEngineSettings(settings: controller.settings) }
    }

    private nonisolated static func translate(_ job: TranslationJob, model: TranslationModel) -> @Sendable (TranslationSession) async -> Void {
        { session in
            guard !Task.isCancelled, await model.job == job else { return }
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
                Menu {
                    ForEach(TranslationEngine.allCases) { engine in
                        Button {
                            controller.model.engine = engine
                        } label: {
                            if controller.model.engine == engine {
                                Label(engine.title + " · " + engine.location, systemImage: "checkmark")
                            } else { Text(engine.title + " · " + engine.location) }
                        }.disabled(!controller.settings.isTranslationEngineAvailable(engine))
                    }
                    Divider()
                    Button("管理翻译引擎…") { showEngineSettings = true }
                } label: { Text(controller.model.engine.title) }
                .accessibilityLabel("翻译引擎")
                .accessibilityValue(controller.model.engine.title + " · " + controller.model.engine.location)
            }
            Button("关闭翻译", systemImage: "xmark") { controller.dismiss() }
                .labelStyle(.iconOnly).help("关闭翻译 Esc").modifier(PanelHover())
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .frame(height: 45)
    }

    private var editor: some View {
        @Bindable var model = controller.model
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Picker("源语言", selection: $model.source) {
                    Text("自动识别").tag(nil as Locale.Language?)
                    ForEach(TranslationLanguages.options(TranslationLanguages.choices(for: model.engine, system: languages, isTarget: false),
                                                        including: model.source), id: \.self) { language in
                        Text(TranslationLanguages.label(language)).tag(Optional(language))
                    }
                }.labelsHidden().accessibilityLabel("源语言")
                Image(systemName: "arrow.right").foregroundStyle(.secondary).accessibilityHidden(true)
                TranslationTargetPicker(target: Binding(get: { TranslationLanguages.identifier(model.target) },
                                                        set: { model.target = .init(identifier: $0) }),
                                        languages: TranslationLanguages.choices(for: model.engine, system: languages))
                Spacer(minLength: 0)
            }.pickerStyle(.menu).padding(.bottom, 10)
            Text(model.origin.label).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            TranslationSourceEditor(text: $model.text, focused: $inputFocused, entryID: model.entryID,
                                    focusOnOpen: model.focusOnOpen, label: model.origin.label)
                .frame(height: 85)
                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(inputFocused ? Color.accentColor : .clear).allowsHitTesting(false) }
                .padding(.top, 5)
            Divider().padding(.vertical, 10)
            if model.result?.dictionary == nil {
                Text(model.result?.label ?? (model.engine == .youdao ? "结果" : "译文"))
                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
            ScrollView {
                if let entry = model.result?.dictionary {
                    TranslationDictionaryView(entry: entry, pronounce: controller.pronounce, lookUp: controller.lookUp)
                        .padding(.bottom, 8)
                        .id(entry.word)
                } else if let result = model.result {
                    Text(result.text).font(.system(size: 16, weight: .medium)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).accessibilityLabel("\(result.label)，\(result.text)")
                } else if let error = model.error {
                    Text(error).font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                } else if model.job != nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(model.engine == .youdao ? "正在查询…" : "正在翻译…")
                    }.font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else if model.text.isEmpty && (controller.issue == .clipboardEmpty || controller.issue == .clipboardDenied) {
                    Text(controller.issue == .clipboardDenied ? "剪贴板读取被拒绝。可按 ⌘V 手动粘贴。" : "没有可读的剪贴板文本。可按 ⌘V 或直接输入。")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
            }.padding(.top, 5)
        }
        .padding(.horizontal, 18).padding(.top, 10)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    private var footer: some View {
        let model = controller.model
        return VStack(spacing: 0) {
            Divider()
            HStack {
                if let error = model.error, model.result != nil {
                    Text(error).foregroundStyle(.secondary)
                } else if model.engine.isOnline {
                    Label("在线 · 提交后发送", systemImage: "network").foregroundStyle(.secondary)
                } else if model.result != nil {
                    Label(model.engine.location, systemImage: "lock").foregroundStyle(.secondary)
                } else {
                    Text("⌘↩ 翻译").foregroundStyle(.secondary)
                }
                Spacer()
                if let result = model.result {
                    Button(model.copied ? "已复制" : "复制\(result.label)", systemImage: model.copied ? "checkmark" : "doc.on.doc") { controller.copy() }
                        .buttonStyle(.borderless).modifier(PanelHover())
                } else {
                    Button(model.error != nil ? "重试" : model.engine == .youdao ? "查询" : "翻译") { controller.submit() }
                        .controlSize(.small).disabled(!model.canSubmit)
                }
            }.font(.caption).padding(.horizontal, 18).frame(height: 42)
        }
    }

    private func notice(_ title: String, _ detail: String, _ button: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            Text(detail).font(.callout).foregroundStyle(.secondary)
            HStack { Spacer(); Button(button, action: action).controlSize(.small) }
        }.padding(.horizontal, 18).padding(.top, 12)
    }
}
