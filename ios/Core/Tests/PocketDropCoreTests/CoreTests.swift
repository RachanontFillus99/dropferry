import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import PocketDropCore

final class CoreTests: XCTestCase {
    private var temp: URL!
    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: temp) }

    func testAddress() {
        let token = "abcDEF123_-abcDEF123_-abcDEF1234"
        let good = "https://pc.tail1.ts.net:8443/\(token)/"
        XCTAssertEqual(ServerAddress(pasted: good)?.base, good)
        XCTAssertEqual(ServerAddress(pasted: " \(good)upload/\n")?.base, good)
        XCTAssertEqual(ServerAddress(pasted: String(good.dropLast()))?.base, good)
        for bad in ["", "hello", "http://100.64.0.1:8917/\(token)/", "https://example.com/", "https://example.com/short/",
                    "https://example.com/\(token)/other", "https://u:p@example.com/\(token)/"] {
            XCTAssertNil(ServerAddress(pasted: bad), bad)
        }
        XCTAssertEqual(ServerAddress(pasted: good)?.displayName, "pc.tail1.ts.net")
    }

    func testUploadURL() {
        let server = ServerAddress(pasted: "https://pc.ts.net/abcDEF123_-abcDEF12/")!
        let request = server.upload(name: "a b/100% #1?.txt", to: "iPad & me", device: "ไอโฟน")!
        XCTAssertEqual(request.url?.absoluteString,
                       "https://pc.ts.net/abcDEF123_-abcDEF12/upload/a%20b/100%25%20%231%3F.txt?to=iPad%20%26%20me")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Device"), "%E0%B9%84%E0%B8%AD%E0%B9%82%E0%B8%9F%E0%B8%99")
        XCTAssertEqual(server.upload(name: "e\u{301}", to: "pc", device: "")?.url?.path.hasSuffix("/\u{e9}"), true)
        XCTAssertNil(server.file("https://evil.example/x", device: ""))
    }

    func testFolderAndNames() throws {
        let folder = temp.appendingPathComponent("Trip")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("day 1"), withIntermediateDirectories: true)
        for name in ["b.txt", ".DS_Store", "day 1/a.txt"] {
            try Data("x".utf8).write(to: folder.appendingPathComponent(name))
        }
        try FileManager.default.createSymbolicLink(at: folder.appendingPathComponent("link"), withDestinationURL: temp)
        XCTAssertEqual(try FolderPlan.items(in: folder).map(\.name), ["Trip/b.txt", "Trip/day 1/a.txt"])

        try Data().write(to: folder.appendingPathComponent(".c.txt.icloud"))
        XCTAssertThrowsError(try FolderPlan.items(in: folder))

        var taken = Set<String>()
        XCTAssertEqual(["a.jpg", "A.jpg", "a.jpg", "x"].map { FolderPlan.uniqueName($0, taken: &taken) },
                       ["a.jpg", "A (2).jpg", "a (3).jpg", "x"])
        XCTAssertEqual(FolderPlan.freeURL(in: folder, name: "..\\..\\b.txt").lastPathComponent, "b (2).txt")
        XCTAssertEqual(FolderPlan.freeURL(in: folder, name: "..").lastPathComponent, "file")
    }

    func testReconcileMarksLostTransfers() async throws {
        let store = try TransferStore(root: temp)
        let engine = TransferEngine(sessionID: "s", configuration: .ephemeral, store: store, downloads: temp)
        let mine = Transfer(direction: .upload, name: "a", target: "pc", size: 1, sessionID: "s")
        let other = Transfer(direction: .upload, name: "b", target: "pc", size: 1, sessionID: "share")
        try store.save(mine); try store.save(other)
        let changed = expectation(description: "changed")
        engine.onChange = { _ in changed.fulfill() }
        engine.reconcile(olderThan: -1)
        await fulfillment(of: [changed], timeout: 5)
        XCTAssertEqual(store.load(mine.id)?.state, .failed)
        XCTAssertEqual(store.load(other.id)?.state, .active)
    }
}

/// Talks to the real server.py. Needs PD_TEST_URL and PD_TEST_INBOX; skipped otherwise.
final class LiveServerTests: XCTestCase {
    func testRoundTrip() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let address = env["PD_TEST_URL"], let inbox = env["PD_TEST_INBOX"] else { throw XCTSkip("no server") }
        let server = try XCTUnwrap(ServerAddress(address, schemes: ["http", "https"]))
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try TransferStore(root: temp)
        let downloads = temp.appendingPathComponent("Downloads")
        let engine = TransferEngine(sessionID: "t", configuration: .default, store: store, downloads: downloads)
        let api = PocketDropAPI(server: server, device: "ไอโฟน เทสต์")

        func run(_ transfers: [Transfer], server: ServerAddress = server) async throws {
            let finished = expectation(description: "finished")
            finished.expectedFulfillmentCount = transfers.count
            engine.onChange = { if $0.state != .active { finished.fulfill() } }
            for transfer in transfers { try engine.start(transfer, server: server, device: api.device) }
            await fulfillment(of: [finished], timeout: 40)
        }

        // A folder with Thai and awkward names, an empty file and a 30 MB file, to the PC.
        let folder = temp.appendingPathComponent("ทริป 100% #1")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("วันแรก"), withIntermediateDirectories: true)
        let big = Data((0..<30_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        try big.write(to: folder.appendingPathComponent("วันแรก/big.bin"))
        try Data().write(to: folder.appendingPathComponent("empty.txt"))
        try Data("สวัสดี".utf8).write(to: folder.appendingPathComponent("โน้ต?.txt"))
        let uploads = try FolderPlan.items(in: folder).map {
            try store.stageUpload($0.url, name: $0.name, to: "pc", sessionID: "t")
        }
        XCTAssertEqual(uploads.count, 3)
        try await run(uploads)
        for upload in uploads {
            let result = store.load(upload.id)
            XCTAssertEqual(result?.state, .done, "\(upload.name): \(result?.message ?? "")")
            XCTAssertFalse(FileManager.default.fileExists(atPath: store.stagedFile(upload.id).path))
        }
        let received = URL(fileURLWithPath: inbox).appendingPathComponent("ทริป 100% #1")
        XCTAssertEqual(try Data(contentsOf: received.appendingPathComponent("วันแรก/big.bin")), big)
        XCTAssertEqual(try Data(contentsOf: received.appendingPathComponent("empty.txt")).count, 0)
        XCTAssertEqual(try String(contentsOf: received.appendingPathComponent("โน้ต_.txt"), encoding: .utf8), "สวัสดี")

        // Send to this same device, then list, download and delete it.
        let note = temp.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: note)
        try await run([store.stageUpload(note, name: "note.txt", to: api.device, sessionID: "t")])
        let file = try await XCTUnwrapAsync(try await api.files().first { $0.name == "note.txt" })
        let download = Transfer(direction: .download, name: file.name, target: file.url, size: file.size, sessionID: "t")
        try store.save(download)
        try await run([download])
        let saved = try XCTUnwrap(store.load(download.id)?.savedName)
        XCTAssertEqual(try String(contentsOf: downloads.appendingPathComponent(saved), encoding: .utf8), "hello")
        try await api.delete(file)
        let left = try await api.files()
        XCTAssertFalse(left.contains(file))
        let devices = try await api.devices()
        XCTAssertTrue(devices.contains(api.device))
        let history = try await api.history()
        XCTAssertEqual(history.first?.name, "note.txt")
        try await api.sendText("ลิงก์ https://example.com")

        // Missing file and wrong token must end as failures, and a failed upload keeps its copy for a retry.
        let gone = Transfer(direction: .download, name: "x", target: file.url, size: 1, sessionID: "t")
        try store.save(gone)
        try await run([gone])
        XCTAssertEqual(store.load(gone.id)?.state, .failed)
        let retry = try store.stageUpload(note, name: "retry.txt", to: "pc", sessionID: "t")
        let wrong = ServerAddress(server.base.replacingOccurrences(of: "/test", with: "/nope"), schemes: ["http"])!
        try await run([retry], server: wrong)
        XCTAssertEqual(store.load(retry.id)?.state, .failed)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.stagedFile(retry.id).path))
        try await run([retry])
        XCTAssertEqual(store.load(retry.id)?.state, .done)
    }

    private func XCTUnwrapAsync<T>(_ value: T?) async throws -> T { try XCTUnwrap(value) }
}

final class PairingTests: XCTestCase {
    private let fingerprint = String(repeating: "A", count: 43)

    func testLink() throws {
        let link = try XCTUnwrap(PairingLink(" dropferry://pair?v=1&h=192.168.1.5,my-pc.local,8.8.8.8,evil.example&p=8918&f=\(fingerprint)&c=abc\n"))
        XCTAssertEqual(link.hosts, ["192.168.1.5", "my-pc.local"], "only local addresses are kept")
        for bad in ["", "https://pc.ts.net/abcDEF123_-abcDEF12/", "dropferry://pair?v=2&h=10.0.0.1&p=1&f=\(fingerprint)&c=a",
                    "dropferry://pair?v=1&h=evil.example&p=1&f=\(fingerprint)&c=a", "dropferry://pair?v=1&h=10.0.0.1&p=0&f=\(fingerprint)&c=a",
                    "dropferry://pair?v=1&h=10.0.0.1&p=1&f=short&c=a", "dropferry://pair?v=1&h=10.0.0.1&p=1&f=\(fingerprint)"] {
            XCTAssertNil(PairingLink(bad), bad)
        }
        for host in ["172.32.0.1", "1.2.3", "10.0.0.256", "10.0.0.1.evil.com", "127.0.0.1", ".local", "a.b.local", "a/b.local", "10.0.0.1:80"] {
            XCTAssertFalse(PairingLink.isLocal(host), host)
        }
    }

    func testPlace() throws {
        XCTAssertEqual(PCPlace(typed: " 192.168.1.20 ")?.hosts, ["192.168.1.20"])
        XCTAssertEqual(PCPlace(typed: "My-PC:9000"), PCPlace(hosts: "my-pc.local", port: "9000"))
        for bad in ["", "8.8.8.8", "evil.example", "10.0.0.1:0", "10.0.0.1:x", "10.0.0.1:1:2", "a/b", "https://10.0.0.1", "me@pc"] {
            XCTAssertNil(PCPlace(typed: bad), bad)
        }
        XCTAssertNil(PCPlace(hosts: "evil.example,8.8.8.8", port: "8918"), "the list nearby is not trusted either")
    }

    #if canImport(Security)
    /// The same example is in test_lan.py.
    func testNumberLikeThePC() {
        XCTAssertEqual(Pairing.number(fingerprint: fingerprint, promise: Data(0..<32), pcPart: Data(repeating: 1, count: 32),
                                      phonePart: Data(repeating: 2, count: 32)), "730270")
    }

    func testNearbyPC() async throws {
        guard let work = ProcessInfo.processInfo.environment["DF_WORK"].map(URL.init(fileURLWithPath:)) else { throw XCTSkip("no PC") }
        func place() async throws -> PCPlace {
            let file = work.appendingPathComponent("link")
            try? FileManager.default.removeItem(at: file)
            while !FileManager.default.fileExists(atPath: file.path) { try await Task.sleep(nanoseconds: 100_000_000) }
            let link = try XCTUnwrap(PairingLink(String(contentsOf: file, encoding: .utf8)))
            return try XCTUnwrap(PCPlace(hosts: link.hosts.joined(separator: ","), port: String(link.port)))
        }
        let check = work.appendingPathComponent("check")
        try? FileManager.default.removeItem(at: check)
        let pc = try await Pairing.pair(try await place(), name: "Nearby") { number in
            while (try? String(contentsOf: check, encoding: .utf8))?.count != 6 { try? await Task.sleep(nanoseconds: 50_000_000) }
            return (try? String(contentsOf: check, encoding: .utf8)) == number
        }
        let api = PocketDropAPI(server: try XCTUnwrap(ServerAddress(pc)), device: "Nearby")
        _ = try await api.files()
        try await api.unpair()
        do { _ = try await Pairing.pair(try await place(), name: "No") { _ in false }; XCTFail("connected without a yes") } catch {
            XCTAssertEqual(error as? PocketDropError, .notSame)
        }
    }
    #endif

    func testStored() throws {
        let pc = PairedPC(name: "PC", hosts: ["10.0.0.1", "pc.local"], port: 8918, fingerprint: fingerprint, key: "id.key")
        let server = try XCTUnwrap(ServerAddress(pc.moving("pc.local")))
        XCTAssertEqual(server.base, "https://pc.local:8918/v1/")
        XCTAssertEqual(ServerAddress(stored: server.stored), server)
        let request = try XCTUnwrap(server.upload(name: "a.txt", to: "pc", device: "me"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Dropferry-Key"), "id.key")
        XCTAssertFalse(request.url!.absoluteString.contains("key"))
        let old = "https://pc.ts.net/abcDEF123_-abcDEF12/"
        XCTAssertEqual(ServerAddress(stored: Data(old.utf8))?.base, old, "a connection saved by an older version")
    }

    /// Needs ci_pc.py running, with its folder in DF_WORK. Not on Linux, which has no certificate check.
    func testPairedPC() async throws {
        guard let work = ProcessInfo.processInfo.environment["DF_WORK"].map(URL.init(fileURLWithPath:)) else { throw XCTSkip("no PC") }
        let linkFile = work.appendingPathComponent("link"), inbox = work.appendingPathComponent("inbox")
        try FileManager.default.removeItem(at: linkFile)  // asks for a new one
        while !FileManager.default.fileExists(atPath: linkFile.path) { try await Task.sleep(nanoseconds: 100_000_000) }
        let text = try String(contentsOf: linkFile, encoding: .utf8)
        let link = try XCTUnwrap(PairingLink(text))

        // Somebody else's certificate: not found, and the code stays unused.
        let fake = try XCTUnwrap(PairingLink(text.replacingOccurrences(of: link.fingerprint, with: fingerprint)))
        do { _ = try await Pairing.pair(fake, name: "x", patience: 1); XCTFail("wrong certificate accepted") } catch {
            XCTAssertEqual(error as? PocketDropError, .notFound)
        }
        let pc = try await Pairing.pair(link, name: "Test")
        do { _ = try await Pairing.pair(link, name: "again"); XCTFail("code used twice") } catch {
            XCTAssertEqual(error as? PocketDropError, .notAccepted)
        }

        let server = try XCTUnwrap(ServerAddress(pc)), api = PocketDropAPI(server: server, device: "Test")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = try TransferStore(root: temp), downloads = temp.appendingPathComponent("Downloads")
        func run(_ transfer: Transfer, fingerprint: String) async throws -> Transfer? {
            let engine = TransferEngine(sessionID: "t", configuration: .default, store: store, downloads: downloads, fingerprint: { fingerprint })
            let finished = expectation(description: transfer.name)
            engine.onChange = { if $0.state != .active { finished.fulfill() } }
            try engine.start(transfer, server: server, device: "Test")
            await fulfillment(of: [finished], timeout: 40)
            engine.finishAndInvalidate()
            return store.load(transfer.id)
        }
        let file = temp.appendingPathComponent("big.bin"), big = Data((0..<20_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try big.write(to: file)
        let upload = try store.stageUpload(file, name: "ทริป/big.bin", to: "pc", sessionID: "t")
        let refused = try await run(upload, fingerprint: fingerprint)
        XCTAssertEqual(refused?.message, PocketDropError.wrongPC.localizedDescription)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inbox.appendingPathComponent("ทริป").path), "nothing was sent")
        let sent = try await run(upload, fingerprint: pc.fingerprint)
        XCTAssertEqual(sent?.state, .done, sent?.message ?? "")
        XCTAssertEqual(try Data(contentsOf: inbox.appendingPathComponent("ทริป/big.bin")), big)

        var waiting: [RemoteFile] = []
        for _ in 0..<20 where waiting.isEmpty {
            waiting = try await api.files()
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        let ready = try XCTUnwrap(waiting.first)
        let got = try await run(Transfer(direction: .download, name: ready.name, target: ready.url, size: ready.size, sessionID: "t"), fingerprint: pc.fingerprint)
        XCTAssertEqual(try String(contentsOf: downloads.appendingPathComponent(XCTUnwrap(got?.savedName)), encoding: .utf8), "welcome aboard")
        try await api.delete(ready)
        let left = try await api.files()
        XCTAssertEqual(left, [])
        try await api.sendText("hi")
        let hello = try await api.hello()
        XCTAssertFalse(hello.hosts.isEmpty)

        let stranger = PairedPC(name: "", hosts: pc.hosts, port: pc.port, fingerprint: fingerprint, key: pc.key)
        do { _ = try await PocketDropAPI(server: ServerAddress(stranger)!, device: "").files(); XCTFail("wrong certificate") } catch {
            XCTAssertEqual(error as? PocketDropError, .wrongPC)
        }
        try await api.unpair()
        do { _ = try await api.files(); XCTFail("still allowed") } catch { XCTAssertEqual(error as? PocketDropError, .forbidden) }
    }
}
