import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct RemoteFile: Codable, Identifiable, Equatable, Sendable {
    public let name: String
    public let size: Int64
    public let url: String
    public var id: String { url }
}

public struct HistoryItem: Codable, Equatable, Sendable {
    public let time: Int
    public let from: String
    public let to: String
    public let name: String
    public let size: Int64
}

public enum PocketDropError: LocalizedError, Equatable {
    case badAddress, forbidden, textTooLong, server(Int), noFiles, notDownloaded
    case notFound, notAccepted, notSame, wrongPC

    public var errorDescription: String? {
        switch self {
        case .badAddress: "The PC address is not valid"
        case .forbidden: "The PC refused access. Connect again with a new QR code."
        case .textTooLong: "The text is too long"
        case .server(let code): "The PC reported an error (\(code))"
        case .noFiles: "There are no files to send"
        case .notDownloaded: "Some files are still in iCloud. Download the folder in the Files app first."
        case .notFound: "Your PC was not found. Check that both are on the same Wi-Fi, and that Dropferry may use the local network (Settings > Privacy & Security > Local Network)."
        case .notAccepted: "The PC did not accept this device. On the PC, choose “Connect a phone or iPad” again and say yes there."
        case .notSame: "Not connected, because the numbers were not the same. If this happens again, scan the QR code instead."
        case .wrongPC: "This is not the PC you connected, so nothing was sent."
        }
    }

    static func check(_ status: Int, expected: Int) throws {
        if status == expected { return }
        throw status == 403 ? PocketDropError.forbidden : .server(status)
    }
}

/// Short requests that only make sense while the app is open.
public struct PocketDropAPI: Sendable {
    public let server: ServerAddress
    public let device: String

    public init(server: ServerAddress, device: String) {
        self.server = server
        self.device = device
    }

    private func send(_ request: URLRequest?, expected: Int = 200) async throws -> Data {
        guard var request else { throw PocketDropError.badAddress }
        request.timeoutInterval = 15
        let data: Data, response: URLResponse
        do {
            (data, response) = try await PinnedSession.shared(for: server.pc?.fingerprint).data(for: request)
        } catch let error as URLError where error.code == .cancelled && server.pc != nil && !Task.isCancelled {
            throw PocketDropError.wrongPC  // only the certificate check cancels these
        }
        try PocketDropError.check((response as? HTTPURLResponse)?.statusCode ?? 0, expected: expected)
        return data
    }

    /// Asking for the list also registers this device's name on the PC.
    public func files() async throws -> [RemoteFile] {
        try JSONDecoder().decode([RemoteFile].self, from: await send(server.request("list", device: device)))
    }

    public func devices() async throws -> [String] {
        try JSONDecoder().decode([String].self, from: await send(server.request("devices", device: device)))
    }

    public func history() async throws -> [HistoryItem] {
        try JSONDecoder().decode([HistoryItem].self, from: await send(server.request("history", device: device)))
    }

    public func delete(_ file: RemoteFile) async throws {
        try await delete(route: file.url)
    }

    public func delete(route: String) async throws {
        _ = try await send(server.file(route, method: "DELETE", device: device))
    }

    /// Paired PCs only: where the PC can be reached now.
    public func hello() async throws -> Hello {
        try JSONDecoder().decode(Hello.self, from: await send(server.request("hello", device: device)))
    }

    /// Paired PCs only: tells the PC to forget this device.
    public func unpair() async throws {
        _ = try await send(server.request("unpair", method: "POST", device: device))
    }

    /// Puts the text on the PC clipboard. The server refuses more than 100 000 bytes.
    public func sendText(_ text: String) async throws {
        let body = Data(text.utf8)
        guard body.count <= 100_000 else { throw PocketDropError.textTooLong }
        var request = server.request("text", method: "POST", device: device)
        request?.httpBody = body
        request?.setValue("text/plain; charset=utf-8", forHTTPHeaderField: "Content-Type")
        _ = try await send(request)
    }
}
