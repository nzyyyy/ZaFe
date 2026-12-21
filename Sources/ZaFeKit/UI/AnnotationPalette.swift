import SwiftUI

struct AnnotationPalette: View {
    let title: String
    let value: String
    let save: (String) -> Void
    @State private var colors: [CaptureColor]
    @State private var editing: Int?
    @State private var draft = ""
    @GestureState private var dragging: (index: Int, offset: CGFloat)?
    @Environment(\.workspaceTheme) private var theme

    init(title: String, value: String, save: @escaping (String) -> Void) {
        self.title = title
        self.value = value
        self.save = save
        _colors = State(initialValue: Self.decode(value))
    }

    private static func decode(_ value: String) -> [CaptureColor] {
        value.split(separator: " ").compactMap { CaptureColor(hex: String($0)) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold))
            HStack(spacing: 4) {
                ForEach(colors.indices, id: \.self) { index in
                    swatch(index)
                }
                if colors.count < 10 {
                    control("plus", "添加颜色") {
                        draft = CaptureColor(NSColor(theme.accent)).hex
                        editing = colors.count
                    }
                }
            }
            if let editing { editor(editing) }
        }
        .foregroundStyle(theme.ink)
        .onChange(of: value) {
            colors = Self.decode(value)
            editing = nil
        }
    }

    private func swatch(_ index: Int) -> some View {
        let color = colors[index]
        let moving = dragging?.index == index
        return Button {
            draft = color.hex
            editing = editing == index ? nil : index
        } label: {
            Circle().fill(Color(nsColor: color.appKit))
                .overlay(Circle().strokeBorder(theme.line))
                .padding(3)
                .overlay(Circle().strokeBorder(editing == index ? theme.accent : .clear, lineWidth: 2))
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)，颜色 \(index + 1)")
        .accessibilityValue(color.hex)
        .help("编辑 \(color.hex)，拖动调整顺序")
        .offset(x: moving ? dragging?.offset ?? 0 : 0)
        .zIndex(moving ? 1 : 0)
        .simultaneousGesture(DragGesture(minimumDistance: 5, coordinateSpace: .global)
            .updating($dragging) { drag, state, _ in state = (index, drag.translation.width) }
            .onEnded { drag in
                let target = index + Int((drag.translation.width / 30).rounded())
                move(index, to: min(max(0, target), colors.count - 1))
            })
    }

    private func editor(_ index: Int) -> some View {
        let color = CaptureColor(hex: draft)
        return HStack(spacing: 5) {
            ColorPicker("选择颜色", selection: Binding(
                get: { Color(nsColor: color?.appKit ?? .clear) },
                set: { draft = CaptureColor(NSColor($0)).hex }
            )).labelsHidden()
            TextField("#RRGGBB", text: $draft)
                .literalInput(.zafeAnnotation).accessibilityLabel("十六进制颜色")
                .font(.system(size: 12, design: .monospaced)).frame(width: 92)
                .foregroundStyle(color == nil ? theme.dangerColor : theme.ink)
                .onSubmit { apply(index) }
            if index < colors.count {
                control("chevron.left", "左移") { move(index, to: index - 1) }.disabled(index == 0)
                control("chevron.right", "右移") { move(index, to: index + 1) }.disabled(index == colors.count - 1)
                control("trash", "移除颜色") {
                    colors.remove(at: index)
                    commit()
                }.disabled(colors.count <= 1)
            }
            control("xmark", "取消") { editing = nil }
            control("checkmark", "应用颜色") { apply(index) }.disabled(color == nil)
        }
        .id(index)
    }

    private func control(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { FoldIcon(icon, size: 14).frame(width: 14, height: 14) }
            .buttonStyle(WorkspaceControlStyle()).help(label).accessibilityLabel(label)
    }

    private func apply(_ index: Int) {
        guard let color = CaptureColor(hex: draft) else { return }
        if index == colors.count { colors.append(color) } else { colors[index] = color }
        commit()
    }

    private func move(_ index: Int, to target: Int) {
        guard colors.indices.contains(target), index != target else { return }
        let color = colors.remove(at: index)
        colors.insert(color, at: target)
        commit()
    }

    private func commit() {
        editing = nil
        save(colors.map(\.hex).joined(separator: " "))
    }
}
