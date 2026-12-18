import Foundation
import UniformTypeIdentifiers

extension LibraryStore {
    func listSummary(for record: LibraryRecord) -> String {
        guard record.kind == .files else { return record.subtitle }
        let references = record.references
        guard let first = references.first else { return record.subtitle }
        let url = (try? first.resolved().url) ?? URL(fileURLWithPath: first.path)
        let values = try? url.resourceValues(forKeys: [.contentTypeKey, .fileSizeKey])
        let type = values?.contentType?.localizedDescription
            ?? UTType(filenameExtension: url.pathExtension)?.localizedDescription
            ?? (first.isDirectory ? "文件夹" : "文件")
        var components = [references.count > 1 ? "\(references.count) 项" : type]
        if references.count == 1, let size = values?.fileSize {
            components.append(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
        }
        if references.contains(where: { !fileIsAvailable($0) }) {
            components.append("引用不可用")
        }
        components.append(first.path)
        return components.joined(separator: " · ")
    }
}

enum LibraryTime {
    static func string(for date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        if calendar.isDateInToday(date) {
            return date.formatted(.dateTime.hour().minute())
        }
        if calendar.isDateInYesterday(date) {
            return "昨天"
        }
        if calendar.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.twoDigits).day(.twoDigits))
        }
        return date.formatted(.dateTime.year().month(.twoDigits).day(.twoDigits))
    }
}
