import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import CryptoKit
import Security
#endif

/// A PC on the home network that said yes to this device.
public struct PairedPC: Codable, Equatable, Sendable {
    public var name: String
    /// Private addresses and "name.local"; the one that answered last comes first.
    public var hosts: [String]
    public let port: Int
    /// SHA-256 of the PC's certificate, from the QR code. Any other certificate is refused.
    public let fingerprint: String
    /// This device's own key. The PC can withdraw it.
    public let key: String

    /// For trying the app without a PC. Nothing is ever sent to it.
    public static let example = PairedPC(name: "Example PC", hosts: ["example.local"], port: 1, fingerprint: "", key: "")

    public func moving(_ host: String) -> PairedPC {
        var copy = self
        copy.hosts = [host] + hosts.filter { $0 != host }
        return copy
    }
}

public struct Hello: Codable, Sendable {
    public let name: String
    public let hosts: [String]
}

/// What the QR code says: dropferry://pair?v=1&h=<hosts>&p=<port>&f=<fingerprint>&c=<one-time code>
public struct PairingLink: Equatable, Sendable {
    public let hosts: [String]
    public let port: Int
    public let fingerprint: String
    let code: String

    public init?(_ text: String) {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "dropferry", parts.host == "pair" else { return nil }
        var values: [String: String] = [:]
        for item in parts.queryItems ?? [] { values[item.name] = item.value }
        let hosts = (values["h"] ?? "").split(separator: ",").map(String.init).filter(Self.isLocal)
        guard values["v"] == "1", !hosts.isEmpty, let port = values["p"].flatMap(Int.init), (1...65535).contains(port),
              let fingerprint = values["f"], fingerprint.count == 43, let code = values["c"], !code.isEmpty else { return nil }
        (self.hosts, self.port, self.fingerprint, self.code) = (Array(hosts.prefix(8)), port, fingerprint, code)
    }

    /// Private IPv4 addresses (100.64/10 is Tailscale) and "name.local", so a code can never point to the internet.
    public static func isLocal(_ host: String) -> Bool {
        if host.hasSuffix(".local") {
            let name = host.dropLast(6)
            return !name.isEmpty && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
        let numbers = host.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard numbers.count == 4, let a = numbers[0], let b = numbers[1], numbers[2] != nil, numbers[3] != nil else { return false }
        return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 100 && (64...127).contains(b))
    }
}

/// Where a PC could be, from the list of PCs nearby or typed by hand. It says nothing about who really is there.
public struct PCPlace: Equatable, Sendable {
    public let hosts: [String]
    public let port: Int

    public init?(hosts: String, port: String) {
        let good = hosts.split(separator: ",").map(String.init).filter(PairingLink.isLocal)
        guard !good.isEmpty, let port = Int(port), (1...65535).contains(port) else { return nil }
        (self.hosts, self.port) = (Array(good.prefix(8)), port)
    }

    /// "192.168.1.20", "my-pc", "my-pc.local", each perhaps with ":port".
    public init?(typed text: String) {
        let parts = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().split(separator: ":", omittingEmptySubsequences: false)
        guard let host = parts.first, parts.count <= 2 else { return nil }
        self.init(hosts: host.contains(".") ? String(host) : "\(host).local", port: parts.count == 2 ? String(parts[1]) : "8918")
    }
}

public enum Pairing {
    private struct Answer: Decodable { let key: String, name: String }
    private struct Promise: Encodable { let promise: String }
    private struct Talk: Decodable { let id: String, part: String }
    private struct Reveal: Encodable { let id: String, part: String, name: String }
    private struct Wish: Encodable { let code: String, name: String, check: String }

    /// Finds the PC, then waits for the person there to say yes. In between, `found` gets the number that both
    /// screens show, so that somebody who photographed the code cannot slip in first.
    public static func pair(_ link: PairingLink, name: String, patience: TimeInterval = 25,
                            found: @Sendable (String) async -> Void = { _ in }) async throws -> PairedPC {
        // The first tries fail while iOS asks whether the app may use the local network.
        let end = Date().addingTimeInterval(patience)
        var answered: String?
        repeat {
            answered = await firstReachable(link.hosts, port: link.port, fingerprint: link.fingerprint)
            if answered == nil { try await Task.sleep(nanoseconds: 700_000_000) }
        } while answered == nil && Date() < end
        guard let host = answered, let url = URL(string: "https://\(host):\(link.port)/pair") else { throw PocketDropError.notFound }
        let check = String(Int.random(in: 100...999))
        await found(check)
        var request = URLRequest(url: url, timeoutInterval: 75)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(Wish(code: link.code, name: name, check: check))
        let (data, response) = try await PinnedSession.shared(for: link.fingerprint).data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PocketDropError.notAccepted }
        let answer = try JSONDecoder().decode(Answer.self, from: data)
        return PairedPC(name: answer.name, hosts: link.hosts, port: link.port, fingerprint: link.fingerprint, key: answer.key).moving(host)
    }

    #if canImport(Security)
    /// Without a QR code the certificate is not known yet, so somebody in between could show their own. Both screens
    /// therefore show six digits made from the certificate and a random part of each side. `same` shows them and
    /// tells whether the PC has the same. lan.py explains why nobody can make them match.
    public static func pair(_ place: PCPlace, name: String, patience: TimeInterval = 25,
                            same: @escaping @Sendable (String) async -> Bool) async throws -> PairedPC {
        let end = Date().addingTimeInterval(patience)
        var seen: (host: String, fingerprint: String)?
        repeat {
            seen = await CertificateLook.first(place)
            if seen == nil { try await Task.sleep(nanoseconds: 700_000_000) }
        } while seen == nil && Date() < end
        guard let (host, fingerprint) = seen else { throw PocketDropError.notFound }

        // From here on only this certificate, which the number vouches for.
        @Sendable func post<Body: Encodable, Reply: Decodable>(_ path: String, _ body: Body, _ patience: TimeInterval) async throws -> Reply {
            guard let url = URL(string: "https://\(host):\(place.port)/\(path)") else { throw PocketDropError.badAddress }
            var request = URLRequest(url: url, timeoutInterval: patience)
            request.httpMethod = "POST"
            request.httpBody = try JSONEncoder().encode(body)
            let (data, response) = try await PinnedSession.shared(for: fingerprint).data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw PocketDropError.notAccepted }
            return try JSONDecoder().decode(Reply.self, from: data)
        }
        var random = SystemRandomNumberGenerator()
        let part = Data((0..<32).map { _ in UInt8.random(in: 0...255, using: &random) })
        let promise = Data(SHA256.hash(data: part))
        let talk: Talk = try await post("nearby/start", Promise(promise: Base64URL.encode(promise)), 15)
        guard let pcPart = Base64URL.decode(talk.part), pcPart.count == 32 else { throw PocketDropError.notAccepted }

        let reveal = Reveal(id: talk.id, part: Base64URL.encode(part), name: name)
        let answer = Task { try await post("nearby/reveal", reveal, 75) as Answer }
        let agreed = await same(number(fingerprint: fingerprint, promise: promise, pcPart: pcPart, phonePart: part))
        @Sendable func paired(_ answer: Answer) -> PairedPC {
            PairedPC(name: answer.name, hosts: place.hosts, port: place.port, fingerprint: fingerprint, key: answer.key).moving(host)
        }
        guard agreed else {
            // If the PC says yes all the same, give the key straight back.
            Task {
                if let answer = try? await answer.value, let server = ServerAddress(paired(answer)) {
                    try? await PocketDropAPI(server: server, device: name).unpair()
                }
            }
            throw PocketDropError.notSame
        }
        return paired(try await answer.value)
    }

    static func number(fingerprint: String, promise: Data, pcPart: Data, phonePart: Data) -> String {
        let whole = SHA256.hash(data: Data("dropferry nearby 1\n\(fingerprint)\n".utf8) + promise + pcPart + phonePart)
        let digits = String(whole.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) } % 1_000_000)
        return String(repeating: "0", count: 6 - digits.count) + digits
    }
    #endif

    /// Tries all addresses at once. Only the PC with the right certificate counts.
    public static func firstReachable(_ hosts: [String], port: Int, fingerprint: String) async -> String? {
        await withTaskGroup(of: String?.self) { group in
            for host in hosts where PairingLink.isLocal(host) {
                group.addTask {
                    guard let url = URL(string: "https://\(host):\(port)/") else { return nil }
                    // No key is sent here, so the right answer is a refusal.
                    let request = URLRequest(url: url, timeoutInterval: 4)
                    let response = try? await PinnedSession.shared(for: fingerprint).data(for: request).1
                    return response is HTTPURLResponse ? host : nil
                }
            }
            for await host in group {
                if let host {
                    group.cancelAll()
                    return host
                }
            }
            return nil
        }
    }
}

/// Sessions for short requests. With a fingerprint they accept that one certificate and nothing else.
final class PinnedSession: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sessions: [String: URLSession] = [:]
    private let fingerprint: String

    private init(_ fingerprint: String) { self.fingerprint = fingerprint }

    static func shared(for fingerprint: String?) -> URLSession {
        guard let fingerprint else { return .shared }
        lock.lock()
        defer { lock.unlock() }
        if let session = sessions[fingerprint] { return session }
        let session = URLSession(configuration: .ephemeral, delegate: PinnedSession(fingerprint), delegateQueue: nil)
        sessions[fingerprint] = session
        return session
    }

    #if !canImport(FoundationNetworking)
    /// A PC never sends the app elsewhere.
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
    #endif

    #if canImport(Security)
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (answer, credential) = Pin.answer(challenge, fingerprint: fingerprint)
        completionHandler(answer, credential)
    }
    #endif
}

#if canImport(Security)
enum Pin {
    static func answer(_ challenge: URLAuthenticationChallenge, fingerprint: String?)
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        guard let fingerprint, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            return (.performDefaultHandling, nil)
        }
        guard let trust = challenge.protectionSpace.serverTrust,
              let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              Self.fingerprint(certificate) == fingerprint else {
            return (.cancelAuthenticationChallenge, nil)
        }
        return (.useCredential, URLCredential(trust: trust))
    }

    static func fingerprint(_ certificate: SecCertificate) -> String {
        Base64URL.encode(Data(SHA256.hash(data: SecCertificateCopyData(certificate) as Data)))
    }
}

enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        let plain = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: plain + String(repeating: "=", count: (4 - plain.count % 4) % 4))
    }
}

/// Only looks at the certificate a PC shows, and hangs up before anything is sent.
private final class CertificateLook: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var fingerprint: String?

    static func first(_ place: PCPlace) async -> (host: String, fingerprint: String)? {
        await withTaskGroup(of: (host: String, fingerprint: String)?.self) { group in
            for host in place.hosts {
                group.addTask {
                    guard let url = URL(string: "https://\(host):\(place.port)/") else { return nil }
                    let look = CertificateLook()
                    let session = URLSession(configuration: .ephemeral, delegate: look, delegateQueue: nil)
                    defer { session.finishTasksAndInvalidate() }
                    _ = try? await session.data(for: URLRequest(url: url, timeoutInterval: 4))
                    return look.lock.withLock { look.fingerprint }.map { (host, $0) }
                }
            }
            for await seen in group {
                if let seen {
                    group.cancelAll()
                    return seen
                }
            }
            return nil
        }
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if let trust = challenge.protectionSpace.serverTrust,
           let certificate = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first {
            lock.withLock { fingerprint = Pin.fingerprint(certificate) }
        }
        completionHandler(.cancelAuthenticationChallenge, nil)
    }
}
#endif
