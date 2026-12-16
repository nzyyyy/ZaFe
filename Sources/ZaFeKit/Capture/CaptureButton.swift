import AppKit

@MainActor
func captureButton(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> NSButton {
    let button = CaptureActionButton(title: title, action: action)
    button.bezelStyle = .roundRect
    if let symbol { button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title); button.imagePosition = .imageOnly }
    button.setAccessibilityLabel(title)
    button.toolTip = title
    return button
}

@MainActor
private final class CaptureActionButton: NSButton {
    private let run: () -> Void

    init(title: String, action: @escaping () -> Void) {
        run = action
        super.init(frame: .zero)
        self.title = title
        target = self
        self.action = #selector(press)
    }

    required init?(coder: NSCoder) { nil }
    @objc private func press() { run() }
}
