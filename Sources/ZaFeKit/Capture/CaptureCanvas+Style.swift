import AppKit

@MainActor
extension CaptureCanvas {
    func defaultStyle(for tool: MarkupTool) -> CaptureStyle {
        if let style = styleOverrides[tool] { return style }
        if tool == .highlight { return CaptureAnnotationPreferences.current.highlightStyle }
        if let style = CaptureAnnotationPreferences.current.styles[tool] { return style }
        var style = CaptureStyle()
        switch tool {
        case .arrow: style.arrow = .classic
        case .pencil: style.smooth = true
        case .eraser: style.area = .brush
        case .text:
            style.textStyle.bold = false
            style.textStyle.wrap = .word
        case .watermark: style.alpha = 0.3
        default: break
        }
        return style
    }

    func setHighlightShape(_ shape: HighlightShape) {
        if let index = selectedMark, selectedAnnotation?.tool == .highlight {
            var marks = document.marks
            marks[index].highlightShape = shape
            highlightShape = shape
            commit(marks)
            selectedMark = index
        } else { highlightShape = shape }
    }

    func updateAppearance(_ update: (inout CaptureStyle) -> Void) {
        if var draft = textEdit {
            update(&draft.mark.appearance)
            textEdit = draft
            layoutTextEditor()
            needsDisplay = true
        } else if tool == .autoMosaic {
            update(&toolStyle)
            commit(document.marks.map { mark in
                guard mark.tool == .autoMosaic else { return mark }
                var result = mark
                update(&result.appearance)
                return result
            })
        } else if tool == .watermark, let index = document.marks.lastIndex(where: { $0.tool == .watermark }) {
            update(&toolStyle)
            var marks = document.marks
            update(&marks[index].appearance)
            commit(marks)
        } else if !updateSelectedAnnotation({ update(&$0.appearance) }) {
            update(&toolStyle)
            if var pending, !vertices.isEmpty {
                update(&pending.appearance)
                if pending.appearance.lineMode == .straight { pending.appearance.lineMode = .polyline }
                self.pending = pending
            }
        }
        if (styledAnnotation == nil || tool == .watermark || tool == .autoMosaic), let tool {
            styleOverrides[tool] = toolStyle
            if window?.isVisible == true { CaptureAnnotationPreferences.current.styles[tool] = toolStyle }
        }
        toolChanged?()
    }

    func updateSize(_ size: CGFloat, for tool: MarkupTool) -> Bool {
        let relative = size / max(1, min(bounds.width, bounds.height))
        if var draft = textEdit {
            if draft.note { draft.mark.appearance.noteSize = relative * 100 }
            else { draft.mark.relativeSize = relative }
            textEdit = draft
            layoutTextEditor()
            needsDisplay = true
            return true
        }
        if tool == .watermark, let index = document.marks.lastIndex(where: { $0.tool == .watermark }) {
            var marks = document.marks
            marks[index].relativeSize = relative
            commit(marks)
            return false
        }
        return updateSelectedAnnotation { $0.relativeSize = relative }
    }

    func updateInk(_ index: Int, custom: CaptureColor?) {
        if var draft = textEdit {
            draft.mark.color = index
            draft.mark.appearance.color = custom
            textEdit = draft
            layoutTextEditor()
            needsDisplay = true
        } else if !updateSelectedAnnotation({ $0.color = index; $0.appearance.color = custom }) {
            color = index
            updateAppearance { $0.color = custom }
            if window?.isVisible == true, let tool {
                CaptureAnnotationPreferences.current.colors[tool] = index
                if CaptureAnnotationPreferences.current.commonColor, tool != .highlight {
                    for other in MarkupTool.allCases where other != .highlight {
                        CaptureAnnotationPreferences.current.colors[other] = index
                        var style = defaultStyle(for: other)
                        style.color = custom
                        styleOverrides[other] = style
                        CaptureAnnotationPreferences.current.styles[other] = style
                    }
                }
            }
        }
        toolChanged?()
    }

    func clearAnnotations() {
        finishTextEditing()
        finishDrag()
        vertices = []
        selectedMark = nil
        document.clear()
        changed?()
        needsDisplay = true
        toolChanged?()
    }

    func updateWatermark(_ text: String, date: Date? = nil) {
        var marks = document.marks
        let index = marks.lastIndex { $0.tool == .watermark }
        if text.isEmpty {
            if let index { marks.remove(at: index) }
        } else if let index {
            marks[index].text = text
        } else {
            var mark = newMark(.watermark, points: [.zero])
            mark.style = defaultStyle(for: .watermark)
            mark.color = CaptureAnnotationPreferences.current.colors[.watermark] ?? color
            mark.relativeSize = CGFloat(CaptureAnnotationPreferences.current.sizes[.watermark] ?? 18) / max(1, min(bounds.width, bounds.height))
            mark.text = text
            mark.appearance.timestamp = date ?? captureDate
            marks.append(mark)
        }
        commit(marks)
        if window?.isVisible == true, tool == .watermark { CaptureAnnotationPreferences.current.watermark = text }
    }

    func togglePointer() {
        updateSelectedAnnotation { mark in
            let layout = CaptureMarkLayout(mark, in: bounds)
            mark.appearance.pointer = mark.appearance.pointer == nil
                ? normalized(CGPoint(x: layout.frame.maxX + 28, y: layout.frame.maxY + 22)) : nil
        }
    }
}
