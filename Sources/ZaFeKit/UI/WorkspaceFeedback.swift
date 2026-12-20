import SwiftUI

struct WorkspaceFeedback: View {
    let controller: AppController
    let notice: LibraryNotice
    @Environment(\.workspaceTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false
    private enum Control { case details, action, close }
    @FocusState private var focused: Control?

    private var success: Bool { notice.level == .success }
    private var color: Color {
        switch notice.level {
        case .success: Color(nsColor: theme.color(0x236448, 0x99d8ad))
        case .warning: Color(nsColor: theme.color(0x895200, 0xffd190))
        case .error: theme.dangerColor
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            FoldIcon(success ? "checkmark" : "exclamationmark.circle", size: 16).foregroundStyle(color)
            if expanded {
                ScrollView {
                    Text(notice.message).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(height: 96)
            } else {
                Text(notice.message)
                    .lineLimit(success ? 1 : 2)
                    .textSelection(.enabled)
                    .accessibilityLabel(notice.message)
                    .help(notice.message)
            }
            if !success { Spacer(minLength: 0) }
            if !success && notice.message.count > 18 {
                Button(expanded ? "收起" : "详情") { expanded.toggle() }.fixedSize()
                    .focused($focused, equals: .details)
            }
            if let action = notice.action {
                Button(action.title) { controller.handleNotice(notice) }
                    .foregroundStyle(theme.accent).fixedSize()
                    .focused($focused, equals: .action)
            }
            if !success {
                Button { controller.store.clearNotice(notice) } label: {
                    FoldIcon("xmark", size: 14).frame(width: 24, height: 24).contentShape(Rectangle())
                }.focused($focused, equals: .close).accessibilityLabel("关闭提示").help("关闭提示")
            }
        }
        .font(.system(size: success ? 12 : 13))
        .buttonStyle(.borderless)
        .foregroundStyle(theme.ink)
        .padding(.horizontal, 10).padding(.vertical, success ? 0 : 5)
        .frame(minHeight: 36)
        .background(theme.canvas, in: RoundedRectangle(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(color.opacity(0.24)).allowsHitTesting(false) }
        .accessibilityElement(children: .contain)
        .id(notice.id)
        .onChange(of: focused != nil) { _, value in controller.store.setNoticeFocused(notice, value) }
        .onDisappear { controller.store.setNoticeFocused(notice, false) }
        .onChange(of: notice.id, initial: true) { _, _ in
            expanded = false
            if !success { AccessibilityNotification.Announcement(notice.message).post() }
        }
        .transition(.opacity.animation(reduceMotion ? nil : .easeOut(duration: 0.14)))
    }
}

struct ClipboardStatus: View {
    let clipboard: ClipboardMonitor
    @Environment(\.workspaceTheme) private var theme
    var body: some View {
        let denied = clipboard.state == .denied
        HStack(spacing: 8) {
            FoldIcon("shield", size: 16)
            Text(denied ? "剪贴板访问被拒绝" : "等待剪贴板授权")
            Spacer(minLength: 0)
            Button(denied ? "重试" : "开启记录") { clipboard.resumeByUser() }
            Button("系统设置", action: ClipboardMonitor.openClipboardSettings)
        }
        .font(.system(size: 12)).foregroundStyle(theme.ink)
        .buttonStyle(.borderless)
        .padding(.horizontal, 12).frame(minHeight: 34).background(theme.surface)
    }
}
