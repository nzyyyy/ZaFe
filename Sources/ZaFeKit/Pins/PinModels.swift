import AppKit

enum PinContent: Codable {
    case image
    case text(String)
    case file(FileReference)
}

struct PinRecord: Codable, Identifiable {
    let id: UUID
    var content: PinContent
    var frame: CGRect
    var stackSelection: UUID? = nil
    var dockEdge: PinDockEdge? = nil
    var locked = false
    var passesMouse = false
    var marks: [CaptureMark] = []
    var closedAt: Date?
    var imageEffect: CaptureImageEffect? = nil
}

struct PinArchive {
    let directory: URL
    private var manifest: URL { directory.appendingPathComponent("pins.json") }

    func load() throws -> [PinRecord] {
        guard FileManager.default.fileExists(atPath: manifest.path) else { return [] }
        return try JSONDecoder().decode([PinRecord].self, from: Data(contentsOf: manifest))
    }

    func write(_ records: [PinRecord]) throws {
        try prepareDirectory()
        try JSONEncoder().encode(records).write(to: manifest, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: manifest.path)
    }

    func writeImage(_ png: Data, id: UUID) throws {
        try prepareDirectory()
        let url = imageURL(id)
        try png.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func imageURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString).appendingPathExtension("png") }

    static func prune(_ records: inout [PinRecord], keeping limit: Int = 20) -> [UUID] {
        let closed = records.filter { $0.closedAt != nil }.sorted { $0.closedAt! > $1.closedAt! }
        let removed = Set(closed.dropFirst(limit).map(\.id))
        records.removeAll { removed.contains($0.id) }
        return Array(removed)
    }

    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }
}

