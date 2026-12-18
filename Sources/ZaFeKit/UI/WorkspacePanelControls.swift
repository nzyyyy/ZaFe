import SwiftUI

private struct DividerLine: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: rect.width, y: 0))
        }
    }
}

@MainActor
extension WorkspacePanelStyle {
    func tool(_ name: String, label: String, selected: Bool = false, plain: Bool = false, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: [.native, .geometry].contains(theme) ? 17 : theme.buttonRadius)
        return Button(action: action) { Image(systemName: name).frame(width: 34, height: 34).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label).help(label)
            .foregroundStyle(plain || theme == .geometry ? ink : theme.chromeInk)
            .background {
                if !plain {
                    shape.fill(selected ? theme.selection : toolFill)
                        .overlay(shape.strokeBorder(selected ? accent : theme == .comic ? ink : line))
                        .shadow(color: .black.opacity(theme == .comic ? 1 : 0.12), radius: theme == .native ? 2 : 0,
                                x: theme == .comic ? 2 : 0, y: 1)
                }
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func search(_ prompt: String, query: Binding<String>, host: (any QuickSearchHost)? = nil,
                origin: OperationOrigin = .quickPanel) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
            if let host {
                QuickInput(controller: host.controller, note: nil, prompt: prompt, origin: origin,
                           getSearchValue: { [weak host] in host?.currentQuery ?? "" },
                           onSearch: { [weak host] query in host?.performSearch(query) })
                if !query.wrappedValue.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { query.wrappedValue = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            } else {
                TextField(prompt, text: query).textFieldStyle(.plain).foregroundStyle(ink)
                Spacer()
            }
        }
        .foregroundStyle(muted).padding(.horizontal, 9)
        .frame(height: theme == .graphite ? 31 : theme == .paper ? 35 : 36)
        .background(searchFill, in: RoundedRectangle(cornerRadius: theme == .native ? 18 : theme.buttonRadius))
        .overlay {
            if theme == .paper {
                muted.frame(height: 1).frame(maxHeight: .infinity, alignment: .bottom)
            } else {
                RoundedRectangle(cornerRadius: theme == .native ? 18 : theme.buttonRadius)
                    .strokeBorder(separator, style: StrokeStyle(lineWidth: 1, dash: [.blueprint, .collage].contains(theme) ? [3, 3] : []))
            }
        }
    }

    func categories(_ tabs: [LibraryFilter], selection: Binding<LibraryFilter>) -> some View {
        HStack(spacing: 4) {
            ForEach(tabs) { tab in
                if tab == .favorites { line.frame(width: 1, height: 20).padding(.horizontal, 3) }
                Button { selection.wrappedValue = tab } label: {
                    HStack(spacing: 3) {
                        if tab == .favorites { Image(systemName: "star") }
                        Text(tab.label)
                    }
                    .font(.system(size: 11, weight: .medium)).padding(.horizontal, 7).frame(height: 27)
                    .foregroundStyle(tab == selection.wrappedValue ? accent : ink)
                    .background(tab == selection.wrappedValue ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: min(5, theme.buttonRadius)))
                    .overlay { if tab == selection.wrappedValue && theme == .comic { Rectangle().fill(chrome).border(ink).overlay(Text(tab.label).font(.system(size: 11, weight: .bold))) } }
                }.buttonStyle(.plain).accessibilityAddTraits(tab == selection.wrappedValue ? .isSelected : [])
            }
        }
    }

    func message(_ text: String, symbol: String, loading: Bool = false) -> some View {
        HStack {
            if loading { ProgressView().controlSize(.small) }
            else { Image(systemName: symbol).accessibilityHidden(true) }
            Text(text)
        }
        .foregroundStyle(ink).padding(12)
        .background(control, in: RoundedRectangle(cornerRadius: theme.buttonRadius))
        .accessibilityElement(children: .combine)
    }

    private func mark(_ kind: RecordKind) -> some View {
        let note = kind == .note
        let size: CGFloat = theme == .graphite ? 28 : 33
        let shape = RoundedRectangle(cornerRadius: theme == .native ? 11 : theme.buttonRadius)
        return ZStack {
            switch theme {
            case .geometry:
                if note { Circle().fill(accent) }
                else { Path { p in p.addLines([CGPoint(x: 16, y: 0), CGPoint(x: 33, y: 33), CGPoint(x: 0, y: 33)]) }.fill(Color.yellow) }
            case .collage:
                Rectangle().fill(note ? Color(nsColor: WorkspaceTheme.Palette.color(0xefd177)) : Color(nsColor: WorkspaceTheme.Palette.color(0xdbc2ed)))
            case .paper: Color.clear
            case .deco:
                UnevenRoundedRectangle(topLeadingRadius: 16, topTrailingRadius: 16)
                    .fill(theme.rail).strokeBorder(line, lineWidth: 2)
            default:
                shape.fill([.pixel, .graphite].contains(theme) ? theme.rail : theme == .comic ? canvas : control)
                    .strokeBorder(separator, style: StrokeStyle(lineWidth: 1, dash: theme == .blueprint ? [3, 3] : []))
            }
            if kind == .image || kind == .files { Image(systemName: kind.symbol) }
            else if theme == .pixel { Text(note ? "▣" : "T").bold() }
            else {
                // web/scripts/core.js 的 note 和 text 路径，按 17pt 图标缩放。
                Path { p in
                    if note {
                        p.addLines([CGPoint(x: 3.5, y: 3), CGPoint(x: 3.5, y: 14), CGPoint(x: 11.5, y: 14),
                                    CGPoint(x: 13.5, y: 12), CGPoint(x: 13.5, y: 3)])
                        p.closeSubpath()
                    }
                    for i in 0..<(note ? 3 : 4) {
                        let y = CGFloat(i * 4 + (note ? 8 : 6)) * 17 / 24
                        p.move(to: CGPoint(x: note ? 5.7 : 3, y: y))
                        p.addLine(to: CGPoint(x: note ? (i == 2 ? 9 : 11.3) : (i == 3 ? 11 : 14), y: y))
                    }
                }.stroke(style: StrokeStyle(lineWidth: 1.2, lineCap: .round, lineJoin: .round)).frame(width: 17, height: 17)
            }
        }
        .frame(width: size, height: size)
        .foregroundStyle(theme == .geometry && note ? .white : [.geometry, .comic, .collage].contains(theme) ? ink : accent)
        .rotationEffect(.degrees(theme == .comic ? -4 : theme == .collage ? (note ? -5 : 5) : 0))
    }

    func recordRow(_ record: LibraryRecord, summary: String, hit: ImageOCRHit?, selected: Bool, hovered: Bool,
                   copyHovered: Bool, copied: Bool = false, thumbnail: CGImage? = nil, multi: Bool = false,
                   onCopyHover: @escaping (Bool) -> Void) -> some View {
        HStack(spacing: 8) {
            if let thumbnail {
                let side: CGFloat = theme == .graphite ? 28 : 33
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                    .frame(width: side, height: side).clipShape(RoundedRectangle(cornerRadius: theme.buttonRadius))
            } else { mark(record.kind).accessibilityLabel(record.kind.label) }
            VStack(alignment: .leading, spacing: 2) {
                Text(record.displayTitle).font(titleFont).frame(height: 18)
                if let hit {
                    Text("图中文字 · \(hit.before)\(Text(hit.match).bold().foregroundStyle(accent))\(hit.after)")
                        .font(captionFont).foregroundStyle(muted).frame(height: 15)
                } else if !summary.isEmpty {
                    Text(summary).font(captionFont).foregroundStyle(muted).frame(height: 15)
                }
            }.lineLimit(1)
            Spacer(minLength: 0)
            if record.isFavorite { Text("★").foregroundStyle(accent).accessibilityLabel("已收藏") }
            Group {
                if copied { Image(systemName: "checkmark").accessibilityLabel("已复制") }
                else if copyHovered { Image(systemName: "doc.on.doc") }
                else { Text(LibraryTime.string(for: record.touchedAt)).font(.system(size: 10, design: .monospaced)) }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(muted).frame(width: 40, height: 30)
            .contentShape(Rectangle()).onHover(perform: onCopyHover)
        }
        .padding(.horizontal, metrics.height == 50 ? 7 : 8)
        .frame(height: metrics.height)
        .background(selected || hovered ? theme.selection : theme == .graphite ? theme.surface : .clear)
        .overlay {
            switch theme {
            case .comic, .pixel, .graphite: RoundedRectangle(cornerRadius: theme.buttonRadius).strokeBorder(separator)
            case .native: EmptyView()
            default:
                DividerLine()
                    .stroke(line, style: StrokeStyle(lineWidth: 1, dash: [.collage, .blueprint].contains(theme) ? [3, 3] : []))
                    .frame(height: 1).clipped().frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
