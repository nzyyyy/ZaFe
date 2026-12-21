import AppKit
import ScreenCaptureKit
import SwiftUI

struct WindowPinSource: Identifiable {
    let window: SCWindow
    let app: String
    let title: String
    let icon: NSImage?
    var id: CGWindowID { window.windowID }

    static func eligible(layer: Int, size: CGSize, pid: pid_t, onScreen: Bool,
                         showOtherDesktops: Bool, title: String) -> Bool {
        layer == 0 && size.width >= 64 && size.height >= 48
            && pid != ProcessInfo.processInfo.processIdentifier
            && (onScreen || (showOtherDesktops && !title.isEmpty))
    }

    @MainActor init?(_ window: SCWindow, showOtherDesktops: Bool) {
        let title = window.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard let owner = window.owningApplication,
              Self.eligible(layer: window.windowLayer, size: window.frame.size, pid: owner.processID,
                            onScreen: window.isOnScreen, showOtherDesktops: showOtherDesktops, title: title) else { return nil }
        self.window = window
        app = owner.applicationName
        self.title = title
        icon = NSRunningApplication(processIdentifier: owner.processID)?.icon
    }

    var subtitle: String {
        title.isEmpty || title == app ? "" : title
    }

    @MainActor var iconPNG: String {
        var rect = CGRect(x: 0, y: 0, width: 40, height: 40)
        guard let image = icon?.cgImage(forProposedRect: &rect, context: nil, hints: nil),
              let data = try? MarkupDocument.png(image) else { return "" }
        return data.base64EncodedString()
    }
}

@MainActor @Observable
final class WindowPinPickerModel {
    var theme: WorkspaceTheme
    var query = "" { didSet { index = 0; navigating = false } }
    private(set) var navigating = false
    var sources: [WindowPinSource] = []
    var index = 0
    var columns = 3
    var message = "正在获取窗口…"
    var revision = 0
    private let defaults: UserDefaults
    private static let desktopsKey = "windowPinShowOtherDesktops"
    var showOtherDesktops: Bool {
        didSet {
            defaults.set(showOtherDesktops, forKey: Self.desktopsKey)
            revision += 1
        }
    }
    var choose: ((WindowPinSource) -> Void)?
    var dismiss: (() -> Void)?
    var matches: [WindowPinSource] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? sources : sources.filter {
            $0.app.localizedStandardContains(term) || $0.title.localizedStandardContains(term)
        }
    }

    init(theme: WorkspaceTheme, defaults: UserDefaults = .standard) {
        self.theme = theme
        self.defaults = defaults
        showOtherDesktops = defaults.bool(forKey: Self.desktopsKey)
    }

    func load() async {
        sources = []
        navigating = false
        index = 0
        message = "正在获取窗口…"
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: !showOtherDesktops)
            guard !Task.isCancelled else { return }
            let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
                as? [[String: Any]] ?? []
            let order = list.compactMap { $0[kCGWindowNumber as String] as? CGWindowID }
            let rank = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0) })
            sources = content.windows.compactMap { WindowPinSource($0, showOtherDesktops: showOtherDesktops) }.sorted {
                rank[$0.id, default: .max] < rank[$1.id, default: .max]
            }
            message = CaptureFailure.noShareableWindows.localizedDescription
        } catch {
            if !Task.isCancelled { message = error.localizedDescription }
        }
    }

    func move(_ key: UInt16, count: Int) {
        guard count > 0, (123...126).contains(key) else { return }
        navigating = true
        switch key {
        case 123: index = max(0, index - 1)
        case 124: index = min(count - 1, index + 1)
        case 125:
            if (index / columns + 1) * columns < count { index = min(index + columns, count - 1) }
        case 126: index = max(0, index - columns)
        default: break
        }
    }
}

@MainActor
final class WindowPinPicker: NSPanel {
    let model: WindowPinPickerModel
    override var canBecomeKey: Bool { true }

    init(theme: WorkspaceTheme, choose: @escaping (WindowPinSource) -> Void) {
        model = WindowPinPickerModel(theme: theme)
        let available = (NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let width = min(760, available.width)
        let height = min(540, available.height)
        let frame = CGRect(x: available.midX - width / 2, y: available.midY - height / 2, width: width, height: height)
        super.init(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "选择画中画窗口"
        level = .normal
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isMovable = true
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        model.columns = width >= 640 ? 3 : width >= 420 ? 2 : 1
        model.dismiss = { [weak self] in self?.close() }
        model.choose = { [weak self] source in
            guard let self, isVisible else { return }
            close()
            choose(source)
        }
        theme.apply(to: self)
        let host = NSHostingView(rootView: WindowPinGrid(model: model))
        host.sizingOptions = []
        contentView = host
    }

    override func close() {
        model.choose = nil
        contentView = nil
        model.sources = []
        super.close()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
           (firstResponder as? NSTextView)?.hasMarkedText() != true {
            switch event.keyCode {
            case 53: close(); return
            case 36, 76:
                let results = model.matches
                if results.indices.contains(model.index) { model.choose?(results[model.index]) }
                return
            case 123...126:
                model.move(event.keyCode, count: model.matches.count)
                return
            default: break
            }
        }
        super.sendEvent(event)
    }
}

private struct WindowPinGrid: View {
    @Bindable var model: WindowPinPickerModel
    @FocusState private var searching: Bool
    private var theme: WorkspaceTheme { model.theme }

    var body: some View {
        let results = model.matches
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label { Text("选择画中画窗口") } icon: { FoldIcon("pip.enter") }.font(theme.titleFont(15))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 16)
                    .contentShape(Rectangle())
                    .gesture(WindowDragGesture())
                Button { model.revision += 1 } label: { FoldIcon("arrow.clockwise") }
                    .help("刷新窗口列表").accessibilityLabel("刷新窗口列表")
                Button { model.dismiss?() } label: { FoldIcon("xmark") }
                    .help("关闭").accessibilityLabel("关闭")
            }
            .buttonStyle(.plain).padding(.horizontal, PanelScrollStyling.columnInset).foregroundStyle(theme.chromeInk).background(theme.chrome)
            HStack(spacing: 12) {
                HStack {
                    FoldIcon("magnifyingglass").foregroundStyle(theme.muted)
                    TextField("搜索应用或窗口名称", text: $model.query).literalInput(.zafeSearch).textFieldStyle(.plain).focused($searching)
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: { FoldIcon("xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("清除搜索")
                    }
                }
                .padding(10).background(theme.surface, in: RoundedRectangle(cornerRadius: theme.buttonRadius))
                .overlay(RoundedRectangle(cornerRadius: theme.buttonRadius).stroke(theme.line))
                Toggle("显示其他桌面窗口", isOn: $model.showOtherDesktops)
                    .toggleStyle(.switch).controlSize(.small).fixedSize()
            }
            .padding(.horizontal, PanelScrollStyling.columnInset).padding(.vertical, 10)
            ScrollViewReader { proxy in
                PanelScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: model.columns), spacing: 12) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, source in
                            WindowPinCard(source: source, theme: theme, selected: model.index == index) {
                                model.choose?(source)
                            }.id(source.id)
                        }
                    }.padding(.vertical, 3)
                }
                .overlay {
                    if results.isEmpty {
                        Text(model.sources.isEmpty ? model.message : "没有匹配的窗口").foregroundStyle(theme.muted)
                    }
                }
                .onChange(of: model.index) {
                    if results.indices.contains(model.index) { proxy.scrollTo(results[model.index].id) }
                }
                .onChange(of: model.query) {
                    if let first = results.first { proxy.scrollTo(first.id, anchor: .top) }
                }
            }
            HStack {
                Text("\(results.count) 个可用窗口")
                Spacer()
                if model.navigating && !results.isEmpty { Text("↩ 打开    Esc 关闭") }
            }.font(.caption).foregroundStyle(theme.muted).padding(.horizontal, PanelScrollStyling.columnInset).padding(.vertical, 10)
        }
        .foregroundStyle(theme.ink).background(theme.canvas)
        .clipShape(RoundedRectangle(cornerRadius: theme.panelRadius))
        .overlay(RoundedRectangle(cornerRadius: theme.panelRadius).strokeBorder(theme.line))
        .onAppear { searching = true }
        .task(id: model.revision) { await model.load() }
    }
}

private struct WindowPinCard: View {
    let source: WindowPinSource
    let theme: WorkspaceTheme
    let selected: Bool
    let choose: () -> Void
    @State private var visible = false
    @State private var hovered = false
    @State private var image: CGImage?
    @State private var failed = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: theme.buttonRadius)
        Button(action: choose) {
            VStack(alignment: .leading, spacing: 7) {
                Rectangle().fill(theme.rail).aspectRatio(16/9, contentMode: .fit)
                    .overlay {
                        if let image {
                            Image(decorative: image, scale: 1).resizable().scaledToFit()
                        } else if failed {
                            Text("预览不可用").font(.caption).foregroundStyle(theme.muted)
                        } else { ProgressView().controlSize(.small) }
                    }.clipShape(shape)
                HStack(spacing: 7) {
                    if let icon = source.icon {
                        Image(nsImage: icon).resizable().frame(width: 26, height: 26)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(source.app).font(theme.titleFont(13))
                        if !source.subtitle.isEmpty {
                            Text(source.subtitle).font(.caption).foregroundStyle(theme.muted).truncationMode(.middle)
                        }
                    }.lineLimit(1).frame(height: 32)
                    Spacer(minLength: 0)
                }
            }
            .padding(7).background(selected || hovered ? theme.selection : theme.surface, in: shape)
            .overlay(shape.strokeBorder(selected || hovered ? theme.accent : theme.line, lineWidth: selected ? 2 : 1))
            .contentShape(shape)
        }
        .buttonStyle(.plain).help(source.title.isEmpty ? source.app : source.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .onHover { hovered = $0 }
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
        .task(id: visible ? (hovered ? 5 : 1) : 0) {
            guard visible else { image = nil; return }
            let filter = SCContentFilter(desktopIndependentWindow: source.window)
            let config = SCStreamConfiguration()
            let size = source.window.frame.size
            let scale = min(460 / size.width, 260 / size.height)
            config.width = max(2, Int(size.width * scale))
            config.height = max(2, Int(size.height * scale))
            config.ignoreShadowsSingleWindow = true
            config.showsCursor = false
            let interval: Duration = hovered ? .milliseconds(200) : .seconds(1)
            while !Task.isCancelled {
                let next = ContinuousClock.now + interval
                do {
                    let frame = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    guard !Task.isCancelled else { return }
                    image = frame
                } catch {
                    guard !Task.isCancelled else { return }
                    image = nil
                    failed = true
                }
                try? await Task.sleep(until: next, clock: .continuous)
            }
        }
    }
}
