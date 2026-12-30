import Foundation

public struct Transfer: Codable, Identifiable, Equatable, Sendable {
    public enum Direction: String, Codable, Sendable { case upload, download }
    public enum State: String, Codable, Sendable { case active, done, failed }

    public let id: UUID
    public let direction: Direction
    /// Uploads: name or "folder/file" for the PC. Downloads: file name.
    public let name: String
    /// Uploads: "pc" or a device name. Downloads: the listing's "url".
    public let target: String
    public let size: Int64
    public let created: Date
    /// The background session that carries it. The share extension uses its own.
    public var sessionID: String
    public var state: State
    public var message: String?
    /// Downloads, once finished: the file name in the downloads folder.
    public var savedName: String?

    public init(direction: Direction, name: String, target: String, size: Int64, sessionID: String) {
        id = UUID()
        self.direction = direction
        self.name = name
        self.target = target
        self.size = size
        created = Date()
        self.sessionID = sessionID
        state = .active
    }
}

/// One small JSON file per transfer, so the app and the share extension can both write without a lock.
public final class TransferStore: @unchecked Sendable {
    public let root: URL
    private var records: URL { root.appendingPathComponent("Transfers", isDirectory: true) }
    private var staging: URL { root.appendingPathComponent("Outgoing", isDirectory: true) }

    public init(root: URL) throws {
        self.root = root
        for folder in [records, staging] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
    }

    private func recordURL(_ id: UUID) -> URL { records.appendingPathComponent("\(id.uuidString).json") }
    public func stagedFile(_ id: UUID) -> URL { staging.appendingPathComponent(id.uuidString) }

    public func save(_ transfer: Transfer) throws {
        try JSONEncoder().encode(transfer).write(to: recordURL(transfer.id), options: .atomic)
    }

    public func load(_ id: UUID) -> Transfer? {
        guard let data = try? Data(contentsOf: recordURL(id)) else { return nil }
        return try? JSONDecoder().decode(Transfer.self, from: data)
    }

    public func all() -> [Transfer] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: records.path)) ?? []
        return names.compactMap { UUID(uuidString: String($0.dropLast(5))) }
            .compactMap(load).sorted { $0.created > $1.created }
    }

    public func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: recordURL(id))
        try? FileManager.default.removeItem(at: stagedFile(id))
    }

    /// Copies a file into the container. iOS may take the original away as soon as the picker or
    /// the share sheet closes, and a background upload has to read from a file that stays put.
    public func stageUpload(_ source: URL, name: String, to destination: String, sessionID: String) throws -> Transfer {
        let size = try source.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        let transfer = Transfer(direction: .upload, name: name, target: destination,
                                size: Int64(size), sessionID: sessionID)
        do {
            try FileManager.default.copyItem(at: source, to: stagedFile(transfer.id))
            try save(transfer)
        } catch {
            remove(transfer.id)
            throw error
        }
        return transfer
    }
}
