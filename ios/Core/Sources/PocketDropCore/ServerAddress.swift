import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The secret address from the QR code: https://<pc>.<tailnet>.ts.net:8443/<token>/
public struct ServerAddress: Equatable, Sendable {
    /// Always ends in "/".
    public let base: String
    /// Set for a PC that was paired over the home network; nil for a server.py address.
    public let pc: PairedPC?

    /// Accepts the QR address, or the ".../upload/" address that page.html copies for the Shortcut.
    /// Only https is accepted: iOS blocks plain http by default.
    public init?(pasted text: String) {
        self.init(text, schemes: ["https"])
    }

    init?(_ text: String, schemes: Set<String>) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed),
              let scheme = parts.scheme?.lowercased(), schemes.contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        let path = parts.path.split(separator: "/").map(String.init)
        guard let token = path.first, token.count >= 16,
              token.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
              path.count == 1 || path == [token, "upload"] else { return nil }
        let port = parts.port.map { ":\($0)" } ?? ""
        base = "\(scheme)://\(host)\(port)/\(token)/"
        pc = nil
    }

    /// The first host is the one in use.
    public init?(_ pc: PairedPC) {
        guard let host = pc.hosts.first else { return nil }
        base = "https://\(host):\(pc.port)/v1/"
        self.pc = pc
    }

    /// What goes in the Keychain, and back.
    public var stored: Data { pc.flatMap { try? JSONEncoder().encode($0) } ?? Data(base.utf8) }

    public init?(stored data: Data) {
        if let pc = try? JSONDecoder().decode(PairedPC.self, from: data) {
            self.init(pc)
        } else {
            self.init(pasted: String(decoding: data, as: UTF8.self))
        }
    }

    /// Safe to show on screen: no secret in it.
    public var displayName: String { pc?.name ?? URL(string: base)?.host ?? "" }

    static func encode(_ text: String) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
    }

    func request(_ route: String, method: String = "GET", device: String) -> URLRequest? {
        guard let url = URL(string: base + route) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let pc {
            request.setValue(pc.key, forHTTPHeaderField: "X-Dropferry-Key")
        } else {
            request.setValue(Self.encode(device), forHTTPHeaderField: "X-Device")
        }
        return request
    }

    /// `name` may be "folder/sub/file.txt"; the server recreates the folders.
    public func upload(name: String, to destination: String, device: String) -> URLRequest? {
        // iOS can hand over decomposed Unicode, which Windows shows as a different name.
        let path = name.precomposedStringWithCanonicalMapping
            .split(separator: "/").map { Self.encode(String($0)) }.joined(separator: "/")
        guard !path.isEmpty else { return nil }
        var request = self.request("upload/\(path)?to=\(Self.encode(destination))", method: "PUT", device: device)
        request?.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return request
    }

    /// `route` is the "url" field of a listing entry.
    public func file(_ route: String, method: String = "GET", device: String) -> URLRequest? {
        guard route.hasPrefix("file/") || route.hasPrefix("mine/") else { return nil }
        return self.request(route, method: method, device: device)
    }
}
