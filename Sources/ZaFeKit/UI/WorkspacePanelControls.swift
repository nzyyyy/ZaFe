import SwiftUI

private struct CategoryHover: ViewModifier {
    let ink: Color
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .overlay {
                RoundedRectangle(cornerRadius: 9)
                    .fill(ink.opacity(hovered ? 0.07 : 0))
                    .allowsHitTesting(false)
            }
            .onHover { hovered = $0 }
    }
}

@MainActor
extension WorkspacePanelStyle {
    func tool(_ name: String, label: String, selected: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) { FoldIcon(name) }
            .buttonStyle(WorkspaceControlStyle()).accessibilityLabel(label).help(label)
            .background(selected ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: 9))
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    func search(_ prompt: String, query: Binding<String>, host: (any QuickSearchHost)? = nil,
                origin: OperationOrigin = .quickPanel) -> some View {
        HStack(spacing: 6) {
            FoldIcon("magnifyingglass")
            if let host {
                QuickInput(controller: host.controller, note: nil, prompt: prompt, origin: origin,
                           getSearchValue: { [weak host] in host?.currentQuery ?? "" },
                           onSearch: { [weak host] query in host?.performSearch(query) },
                           onField: { [weak host] field in host?.searchField = field })
                if host.searchTooLong {
                    Text("内容过长，请缩短").font(.caption).foregroundStyle(theme.dangerColor)
                        .fixedSize().accessibilityLabel("搜索内容过长，请缩短")
                }
                if !query.wrappedValue.isEmpty {
                    Button { query.wrappedValue = "" } label: { FoldIcon("xmark", size: 14) }
                        .buttonStyle(.plain).accessibilityLabel("清空搜索")
                }
            } else {
                TextField(prompt, text: query).literalInput(.zafeSearch).textFieldStyle(.plain).foregroundStyle(ink)
                Spacer()
            }
        }
        .foregroundStyle(muted).padding(.horizontal, 12)
        .frame(height: 40)
        .background(canvas, in: RoundedRectangle(cornerRadius: 11))
        .overlay { RoundedRectangle(cornerRadius: 11).strokeBorder(line) }
        .overlay {
            if host?.searchFocused == true {
                RoundedRectangle(cornerRadius: 11).strokeBorder(accent, lineWidth: 2)
                    .padding(-2).allowsHitTesting(false)
            }
        }
    }

    func categories(_ tabs: [LibraryFilter], selection: Binding<LibraryFilter>) -> some View {
        HStack(spacing: 3) {
            ForEach(tabs) { tab in
                let selected = tab == selection.wrappedValue
                let button = Button { selection.wrappedValue = tab } label: {
                    FoldIcon(tab.symbol).frame(width: 32, height: 32)
                        .foregroundStyle(selected ? accent : ink)
                        .background(selected ? theme.selection : .clear, in: RoundedRectangle(cornerRadius: 9))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(tab.label).help(tab.label)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                if isQuickPanel {
                    button.modifier(CategoryHover(ink: ink))
                } else {
                    button
                }
            }
            Spacer(minLength: 0)
            if tabs.count <= 6 {
                Text(selection.wrappedValue.label).font(captionFont).foregroundStyle(muted)
                    .frame(width: isQuickPanel ? QuickRowTarget.copySize.width : nil)
                    .padding(.trailing, isQuickPanel ? QuickRowTarget.horizontalInset : 0)
            }
        }
    }

    func emptySearch(scoped: Bool, searchAll: @escaping () -> Void, clear: @escaping () -> Void) -> some View {
        VStack(spacing: 8) {
            FoldIcon("magnifyingglass").font(.system(size: 26)).foregroundStyle(muted).accessibilityHidden(true)
            Text("没有匹配的记录").font(.system(size: 13, weight: .semibold))
            HStack(spacing: 6) {
                if scoped { Button("在全部记录中搜索", action: searchAll) }
                Button("清除搜索", action: clear)
            }
            .buttonStyle(WorkspaceControlStyle()).font(.system(size: 12)).padding(.top, 4)
        }
        .padding(12).frame(maxWidth: .infinity)
        .background(control, in: RoundedRectangle(cornerRadius: theme.buttonRadius))
    }

    func message(_ text: String, symbol: String, loading: Bool = false) -> some View {
        HStack {
            if loading { ProgressView().controlSize(.small) }
            else { FoldIcon(symbol).accessibilityHidden(true) }
            Text(text)
        }
        .foregroundStyle(ink).padding(12)
        .background(control, in: RoundedRectangle(cornerRadius: theme.buttonRadius))
        .accessibilityElement(children: .combine)
    }

    func mark(_ kind: RecordKind) -> some View {
        let colors: (UInt32, UInt32) = switch kind {
        case .text: (0xdfe9fc, 0x365f9a)
        case .image: (0xdfd6fc, 0x6945ad)
        case .files: (0xf8d9d2, 0xa74036)
        case .note: (0xf9e7bb, 0x916128)
        }
        return FoldIcon(kind.symbol, size: 21)
            .foregroundStyle(Color(nsColor: WorkspaceTheme.Palette.color(colors.1)))
            .frame(width: 40, height: 42)
            .background(Color(nsColor: WorkspaceTheme.Palette.color(colors.0)), in: FoldShape())
    }

    func recordRow(_ record: LibraryRecord, summary: String, hit: ImageOCRHit?, selected: Bool, hovered: Bool,
                   copyHovered: Bool, copyPressed: Bool = false, copied: Bool = false,
                   thumbnail: CGImage? = nil, multi: Bool = false,
                   onCopyHover: ((Bool) -> Void)? = nil) -> some View {
        let timeSize = isQuickPanel ? QuickRowTarget.copySize : CGSize(width: 40, height: 30)
        let summaryFont = isQuickPanel ? Font.system(size: 11) : captionFont
        return HStack(spacing: 12) {
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1).resizable().scaledToFill()
                    .frame(width: 40, height: 42).clipShape(FoldShape())
            } else { mark(record.kind).accessibilityLabel(record.kind.label) }
            VStack(alignment: .leading, spacing: 2) {
                Text(record.displayTitle).font(titleFont).frame(height: 18)
                if let hit {
                    Text("图中文字 · \(hit.before)\(Text(hit.match).bold().foregroundStyle(accent))\(hit.after)")
                        .font(summaryFont).foregroundStyle(muted).frame(height: 15)
                } else if !summary.isEmpty {
                    Text(summary).font(summaryFont).foregroundStyle(muted).frame(height: 15)
                }
            }.lineLimit(1)
            Spacer(minLength: 0)
            if record.isFavorite { FoldIcon("star.fill", size: 13).foregroundStyle(accent).accessibilityLabel("已收藏") }
            Group {
                if copied { FoldIcon("checkmark").accessibilityLabel("已复制") }
                else if copyHovered { FoldIcon("doc.on.doc") }
                else { Text(LibraryTime.string(for: record.touchedAt)).font(.custom("Menlo", size: 11)) }
            }
            .lineLimit(1).minimumScaleFactor(0.8)
            .foregroundStyle(isQuickPanel && (copyHovered || copied) ? accent : muted)
            .scaleEffect(copyPressed ? 0.92 : 1)
            .frame(width: timeSize.width, height: timeSize.height)
            .background {
                if isQuickPanel && copyHovered {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(accent.opacity(copyPressed ? 0.22 : 0.12))
                        .frame(width: 30, height: 28)
                }
            }
            .contentShape(Rectangle()).onHover { onCopyHover?($0) }
        }
        .padding(.leading, PanelScrollStyling.rowLeadingInset)
        .padding(.trailing, QuickRowTarget.horizontalInset)
        .frame(height: metrics.height)
        .background(selected ? theme.selection : hovered ? ink.opacity(0.055) : .clear)
        .overlay(alignment: .bottomTrailing) {
            if selected {
                Path { p in
                    p.addLines([CGPoint(x: 0, y: 12), CGPoint(x: 12, y: 0), CGPoint(x: 12, y: 12)])
                }.fill(accent).frame(width: 12, height: 12).allowsHitTesting(false)
            }
        }
        .clipShape(FoldShape(radius: 11))
        .contentShape(Rectangle())
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
