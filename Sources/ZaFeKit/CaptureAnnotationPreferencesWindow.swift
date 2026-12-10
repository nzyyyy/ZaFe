import AppKit

@MainActor
final class CaptureAnnotationPreferencesWindow: NSWindow, NSWindowDelegate {
    private var selectedTab = "tools"
    private var theme: WorkspaceTheme = .native
    private let advanced: () -> Void

    init(advanced: @escaping () -> Void) {
        self.advanced = advanced
        let frame = CGRect(x: 0, y: 0, width: 760, height: 548)
        super.init(contentRect: frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        isReleasedWhenClosed = false
        delegate = self
        title = "截图标注设置"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        contentMinSize = CGSize(width: 520, height: 420)
        let native = CaptureOptions(build: CaptureAnnotationSettings().build)
        fallback = native
        let controls = CaptureWebControls(.annotation, frame: CGRect(origin: .zero, size: frame.size), fallback: native.view)
        controls.onAction = { [weak self] action, value in self?.handle(action, value: value) }
        contentView = controls
        center()
    }

    required init?(coder: NSCoder) { nil }

    private var fallback: CaptureOptions?

    func present(theme: WorkspaceTheme) {
        applyTheme(theme)
        NSApp.activate()
        makeKeyAndOrderFront(nil)
        makeFirstResponder(nil)
    }

    func applyTheme(_ theme: WorkspaceTheme) {
        self.theme = theme
        theme.apply(to: self, opaque: true)
        fallback?.workspaceTheme = theme
        pushPreferences()
    }

    func windowDidBecomeKey(_ notification: Notification) { pushPreferences() }

    private func pushPreferences() {
        let preferences = CaptureAnnotationPreferences.current
        let visible = Set((preferences.groups ?? CaptureToolbar.defaultGroups).flatMap { $0 })
        let colors = preferences.palette ?? MarkupDocument.colors.map(CaptureColor.init)
        let style = preferences.styles[.rectangle]
        (contentView as? CaptureWebControls)?.update([
            "theme": theme.rawValue, "tab": selectedTab,
            "tools": MarkupTool.allCases.map { ["id": $0.rawValue, "label": $0.title, "enabled": visible.contains($0)] },
            "colors": colors.map(\.hex), "color": preferences.colors[.rectangle] ?? 0,
            "width": preferences.sizes[.rectangle] ?? 3, "line": (style?.line ?? .solid).rawValue,
            "lineStyles": CaptureLineStyle.allCases.map { ["id": String($0.rawValue), "label": $0.title] },
            "scrollAdjusts": preferences.scrollAdjusts, "allowOutside": preferences.allowOutside,
            "rememberScreenshotTool": preferences.rememberScreenshotTool, "rememberPinTool": preferences.rememberPinTool
        ])
    }

    private func handle(_ action: String, value: String) {
        switch action {
        case "tab":
            guard ["tools", "style", "behavior"].contains(value) else { return }
            selectedTab = value
        case "done": close()
        case "advanced": advanced()
        case "color":
            let count = CaptureAnnotationPreferences.current.palette?.count ?? MarkupDocument.colors.count
            guard let index = Int(value), (0..<count).contains(index) else { return }
            CaptureAnnotationPreferences.current.colors[.rectangle] = index
        case "width":
            guard let width = Int(value), (1...120).contains(width) else { return }
            CaptureAnnotationPreferences.current.sizes[.rectangle] = width
        case "line":
            guard let id = Int(value), let line = CaptureLineStyle(rawValue: id) else { return }
            CaptureAnnotationPreferences.current.styles[.rectangle, default: CaptureStyle()].line = line
        case "scrollAdjusts": CaptureAnnotationPreferences.current.scrollAdjusts = value == "true"
        case "allowOutside": CaptureAnnotationPreferences.current.allowOutside = value == "true"
        case "rememberScreenshotTool": CaptureAnnotationPreferences.current.rememberScreenshotTool = value == "true"
        case "rememberPinTool": CaptureAnnotationPreferences.current.rememberPinTool = value == "true"
        case "reset":
            if selectedTab == "tools" { CaptureAnnotationPreferences.current.groups = nil }
            if selectedTab == "style" {
                CaptureAnnotationPreferences.current.colors[.rectangle] = nil
                CaptureAnnotationPreferences.current.sizes[.rectangle] = nil
                CaptureAnnotationPreferences.current.styles[.rectangle]?.line = nil
            }
            if selectedTab == "behavior" {
                let defaults = CaptureAnnotationPreferences()
                CaptureAnnotationPreferences.current.scrollAdjusts = defaults.scrollAdjusts
                CaptureAnnotationPreferences.current.allowOutside = defaults.allowOutside
                CaptureAnnotationPreferences.current.rememberScreenshotTool = defaults.rememberScreenshotTool
                CaptureAnnotationPreferences.current.rememberPinTool = defaults.rememberPinTool
            }
        default:
            guard action.hasPrefix("tool:"), let tool = MarkupTool(rawValue: String(action.dropFirst(5))) else { return }
            let defaults = CaptureToolbar.defaultGroups
            var groups = CaptureAnnotationPreferences.current.groups ?? defaults
            if value == "true" {
                guard !groups.joined().contains(tool) else { return }
                let siblings = defaults.first { $0.contains(tool) } ?? []
                if let index = groups.firstIndex(where: { $0.contains(where: siblings.contains) }) { groups[index].append(tool) }
                else { groups.append([tool]) }
            } else {
                groups = groups.map { $0.filter { $0 != tool } }.filter { !$0.isEmpty }
            }
            CaptureAnnotationPreferences.current.groups = groups
        }
        pushPreferences()
    }
}
