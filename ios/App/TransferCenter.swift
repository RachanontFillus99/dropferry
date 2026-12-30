import Foundation
import Observation
import Photos
import PocketDropCore
import UIKit
import UniformTypeIdentifiers
import UserNotifications

@MainActor
@Observable
final class TransferCenter {
    static let shared = TransferCenter()

    private(set) var server = SharedConfig.loadServer()
    private(set) var transfers: [Transfer] = [] {
        didSet {
            let started = transfers.filter { $0.state == .active }.map(\.created).min()
            tripStart = started.map { min($0, tripStart ?? $0) }
        }
    }
    /// When the first file of the running trip was added; nil when nothing is running.
    @ObservationIgnored private var tripStart: Date?
    private(set) var progress: [UUID: Double] = [:]
    private(set) var preparing = false
    private(set) var devices = SharedConfig.knownDevices
    var destination = "pc"
    /// The text being written. Kept here because an iPad window that changes size swaps the screens.
    var draft = ""
    var error: String?
    /// What the PC has ready for this device, and whether it answered last time.
    private(set) var remoteFiles: [RemoteFile] = []
    private(set) var reach = Reach.unknown
    enum Reach: Equatable { case unknown, connected, failed(String) }
    /// What is going on while a new PC is being connected.
    private(set) var pairingStep: String?
    /// Six digits to compare with the PC. The answer goes to compared(_:).
    private(set) var number: String?
    @ObservationIgnored private var comparing: CheckedContinuation<Bool, Never>?
    /// Trying the app without a PC: everything looks as usual, but nothing leaves this device.
    private(set) var isExample = false
    #if DEBUG
    @ObservationIgnored private var isDemo = false  // the still picture for the build
    #else
    private let isDemo = false
    #endif

    @ObservationIgnored let store: TransferStore
    /// The app's Documents folder, visible in the Files app.
    @ObservationIgnored let downloads = URL.documentsDirectory
    @ObservationIgnored private let mainSessionID = "\(Bundle.main.bundleIdentifier ?? "PocketDrop").main"
    @ObservationIgnored private var engines: [String: TransferEngine] = [:]
    @ObservationIgnored private var completions: [String: () -> Void] = [:]
    @ObservationIgnored private var finishedInBackground = (done: 0, failed: 0)

    private init() {
        do { store = try TransferStore(root: SharedConfig.container) } catch {
            fatalError("Cannot create the transfer folder: \(error)")
        }
        transfers = store.all()
        #if DEBUG
        // Lets the build's simulator show the main screen without a PC.
        if let demo = ProcessInfo.processInfo.environment["DEMO_SERVER"] {
            isDemo = true
            server = ServerAddress(pasted: demo)
            showDemo()
        }
        // The build pairs with a real Dropferry PC server, sends two files and fetches one.
        if let link = ProcessInfo.processInfo.environment["TEST_LINK"] { Task { await testRun(link) } }
        if ProcessInfo.processInfo.environment["TEST_EXAMPLE"] != nil { Task { await testExample() } }
        if let port = ProcessInfo.processInfo.environment["TEST_NEARBY"] { Task { await testNearby(port) } }
        #endif
    }

    var api: PocketDropAPI? { isExample ? nil : server.map { PocketDropAPI(server: $0, device: SharedConfig.deviceName) } }

    // MARK: Connection

    func connect(_ text: String) {
        if let link = PairingLink(text) {
            Task { await pair(link) }
            return
        }
        // Codes of the first version named any web address, so a stranger's code could have collected files.
        // A connection made with one keeps working, but no new ones are accepted.
        error = "This is not a Dropferry code. On the PC, open Dropferry and choose “Connect a phone or iPad”."
    }

    private func use(_ address: ServerAddress) {
        guard SharedConfig.saveServer(address) else {
            error = "The connection could not be saved to the Keychain"
            return
        }
        server = address
        ShareSuggestion.withdraw()  // of an earlier PC
        reach = .unknown
        remoteFiles = []
        devices = []
        SharedConfig.knownDevices = []
        destination = "pc"
    }

    private func pair(_ link: PairingLink) async {
        guard pairingStep == nil else { return }
        pairingStep = "Looking for your PC…"
        defer { pairingStep = nil }
        do {
            let pc = try await Pairing.pair(link, name: SharedConfig.deviceName) { check in
                await MainActor.run { TransferCenter.shared.pairingStep = "Say yes on your PC if it shows \(check)." }
            }
            if let address = ServerAddress(pc) { use(address) }
        } catch { self.error = error.localizedDescription }
    }

    /// Without the QR code: from the list of PCs nearby, or with a typed address.
    func connect(to place: PCPlace) {
        guard pairingStep == nil else { return }
        pairingStep = "Looking for your PC…"
        Task {
            defer { (pairingStep, number) = (nil, nil) }
            do {
                let pc = try await Pairing.pair(place, name: SharedConfig.deviceName) { await TransferCenter.shared.compare($0) }
                if let address = ServerAddress(pc) { use(address) }
            } catch { self.error = error.localizedDescription }
        }
    }

    private func compare(_ digits: String) async -> Bool {
        await withCheckedContinuation {
            comparing = $0
            number = digits
        }
    }

    func compared(_ same: Bool) {
        number = nil
        pairingStep = "Now say yes on your PC."
        comparing?.resume(returning: same)
        comparing = nil
    }

    /// The router may have given the PC another address. Its certificate shows that it is still the same PC.
    private func findAgain() async -> Bool {
        guard let pc = server?.pc,
              let host = await Pairing.firstReachable(pc.hosts, port: pc.port, fingerprint: pc.fingerprint),
              server?.pc == pc, let address = ServerAddress(pc.moving(host)) else { return false }
        if host != pc.hosts.first, SharedConfig.saveServer(address) { server = address }
        return true
    }

    func disconnect() {
        if isExample { return stopExample() }
        ShareSuggestion.withdraw()
        if server?.pc != nil, let api { Task { try? await api.unpair() } }
        if SharedConfig.saveServer(nil) { server = nil } else { error = "The address could not be removed from the Keychain" }
    }

    func refreshDevices() async {
        if let pc = server?.pc {
            guard let hello = try? await api?.hello(), server?.pc == pc, let host = pc.hosts.first else { return }
            var fresh = pc
            fresh.name = hello.name
            fresh.hosts = [host] + hello.hosts.filter { $0 != host && PairingLink.isLocal($0) }
            if fresh != pc, let address = ServerAddress(fresh), SharedConfig.saveServer(address) { server = address }
            return
        }
        guard let names = try? await api?.devices() else { return }
        devices = names.filter { $0 != SharedConfig.deviceName }
        SharedConfig.knownDevices = devices
        if destination != "pc" && !devices.contains(destination) { destination = "pc" }
    }

    func refreshFiles() async {
        guard !isDemo, let api else { return }
        let asked = server
        do {
            let files = try await api.files()
            guard server == asked else { return }  // the answer of a PC that has been left since
            remoteFiles = files
            reach = .connected
        } catch {
            if Task.isCancelled || server != asked { return }
            let refused = error is PocketDropError && error as? PocketDropError != .wrongPC
            if !refused, await findAgain(), let files = try? await self.api?.files() {
                remoteFiles = files
                reach = .connected
            } else if !Task.isCancelled { reach = .failed(error.localizedDescription) }
        }
    }

    func delete(_ file: RemoteFile) async {
        if isExample { remoteFiles.removeAll { $0 == file } }
        do { try await api?.delete(file) } catch { self.error = error.localizedDescription }
        await refreshFiles()
    }

    // MARK: Sessions

    func connectMainSession() { _ = engine(mainSessionID) }

    private func engine(_ id: String) -> TransferEngine {
        if let engine = engines[id] { return engine }
        let engine = TransferEngine(sessionID: id, configuration: SharedConfig.sessionConfiguration(id),
                                    store: store, downloads: downloads,
                                    fingerprint: { SharedConfig.loadServer()?.pc?.fingerprint })
        engine.onProgress = { id, value in
            DispatchQueue.main.async { MainActor.assumeIsolated { TransferCenter.shared.progress[id] = value } }
        }
        engine.onChange = { transfer in
            DispatchQueue.main.async { MainActor.assumeIsolated { TransferCenter.shared.changed(transfer) } }
        }
        engine.onEventsDelivered = { id in
            DispatchQueue.main.async { MainActor.assumeIsolated { TransferCenter.shared.eventsDelivered(id) } }
        }
        engines[id] = engine
        return engine
    }

    private func changed(_ transfer: Transfer) {
        if let index = transfers.firstIndex(where: { $0.id == transfer.id }) {
            transfers[index] = transfer
        } else {
            transfers.insert(transfer, at: 0)
        }
        guard transfer.state != .active else { return }
        progress[transfer.id] = nil
        if transfer.direction == .upload, transfer.state == .done, !isExample, let server { ShareSuggestion.offer(server) }
        // The PC keeps no copy of what has arrived here.
        if transfer.direction == .download, transfer.state == .done, server?.pc != nil, let api {
            Task {
                try? await api.delete(route: transfer.target)
                await refreshFiles()
            }
        }
        if UIApplication.shared.applicationState != .active {
            if transfer.state == .done { finishedInBackground.done += 1 } else { finishedInBackground.failed += 1 }
        }
    }

    func handleEvents(for id: String, completion: @escaping () -> Void) {
        completions[id] = completion
        _ = engine(id)
    }

    private func eventsDelivered(_ id: String) {
        notifyFinished()
        if id != mainSessionID { engines.removeValue(forKey: id)?.finishAndInvalidate() }
        completions.removeValue(forKey: id)?()
    }

    private func notifyFinished() {
        let (done, failed) = finishedInBackground
        finishedInBackground = (0, 0)
        guard done + failed > 0 else { return }
        let content = UNMutableNotificationContent()
        content.title = "Dropferry"
        content.body = failed == 0 ? "Files finished: \(done)" : "Files finished: \(done), failed: \(failed)"
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func becameActive() {
        finishedInBackground = (0, 0)
        reload()
        Task { await refreshDevices() }
    }

    /// Picks up what the share extension did. Its session is left alone for the first minute, because
    /// the extension may still be running and two processes must not use one session.
    func reload() {
        if isDemo || isExample { return }
        transfers = store.all()
        let active = transfers.filter { $0.state == .active }
        for (id, group) in Dictionary(grouping: active, by: \.sessionID)
        where id == mainSessionID || group.allSatisfy({ $0.created.timeIntervalSinceNow < -60 }) {
            engine(id).reconcile()
        }
    }

    // MARK: Transfers

    func send(_ urls: [URL], removeAfterwards: Bool = false) async {
        guard let server, !urls.isEmpty else { return }
        // Nobody can answer the question in the build's simulator.
        let environment = ProcessInfo.processInfo.environment
        if environment["TEST_LINK"] == nil, environment["TEST_NEARBY"] == nil, !isExample {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        }
        preparing = true
        // Copying a large folder may outlast the moment the user leaves the app.
        var background = UIBackgroundTaskIdentifier.invalid
        let endBackground = {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        // iOS closes an app that does not end its task in time; the copying then resumes with the app.
        background = UIApplication.shared.beginBackgroundTask(withName: "prepare", expirationHandler: endBackground)
        defer {
            preparing = false
            if background != .invalid { endBackground() }
        }
        let first = Stager(store: store, destination: destination, sessionID: mainSessionID)
        let (staged, problems) = await Task.detached { () -> ([Transfer], [String]) in
            var stager = first
            var staged: [Transfer] = [], problems: [String] = []
            for url in urls {
                do { staged += try stager.stage(url) } catch {
                    problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
                if removeAfterwards { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
            }
            return (staged, problems)
        }.value
        for transfer in staged { start(transfer, server) }
        if !problems.isEmpty { error = problems.joined(separator: "\n") }
    }

    func download(_ file: RemoteFile) {
        guard let server else { return }
        start(Transfer(direction: .download, name: file.name, target: file.url, size: file.size, sessionID: mainSessionID), server)
    }

    func retry(_ transfer: Transfer) {
        if let server { start(transfer, server) }
    }

    private func start(_ transfer: Transfer, _ server: ServerAddress) {
        if isExample { return pretend(transfer) }
        do { try engine(mainSessionID).start(transfer, server: server, device: SharedConfig.deviceName) } catch {
            self.error = error.localizedDescription
        }
    }

    /// Cancels it if it is running and takes it off the list. Received files stay where they are.
    func remove(_ transfer: Transfer) {
        if transfer.state == .active, !isExample { engine(transfer.sessionID).cancel(transfer.id) } else { store.remove(transfer.id) }
        transfers.removeAll { $0.id == transfer.id }
        progress[transfer.id] = nil
    }

    /// Received photos and videos that have been put in Photos since the app started.
    private(set) var inPhotos: Set<UUID> = []

    static func isForPhotos(_ transfer: Transfer) -> Bool {
        guard let name = transfer.savedName, let type = UTType(filenameExtension: (name as NSString).pathExtension) else { return false }
        return (type.conforms(to: .image) && type != .svg) || type.conforms(to: .movie)
    }

    static func isVideo(_ transfer: Transfer) -> Bool {
        UTType(filenameExtension: ((transfer.savedName ?? "") as NSString).pathExtension)?.conforms(to: .movie) == true
    }

    func saveToPhotos(_ transfer: Transfer) async {
        guard let name = transfer.savedName, !inPhotos.contains(transfer.id) else { return }
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else {
            error = "Dropferry may not add to Photos. Turn it on in Settings > Apps > Dropferry > Photos."
            return
        }
        let file = downloads.appendingPathComponent(name)
        do {
            try await Self.add(file, Self.isVideo(transfer) ? .video : .photo)
            inPhotos.insert(transfer.id)
        } catch { self.error = "Photos could not take \(transfer.name). Use Share to save it in Files instead." }
    }

    nonisolated private static func add(_ file: URL, _ kind: PHAssetResourceType) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            let options = PHAssetResourceCreationOptions()
            options.originalFilename = file.lastPathComponent
            PHAssetCreationRequest.forAsset().addResource(with: kind, fileURL: file, options: options)
        }
    }

    /// Deletes a received file from this device, and its line in the list.
    func deleteReceived(_ transfer: Transfer) {
        if let name = transfer.savedName {
            let file = downloads.appendingPathComponent(name)
            do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {} catch {
                self.error = error.localizedDescription
                return
            }
        }
        remove(transfer)
    }

    func clearFinished() {
        transfers.filter { $0.state == .done }.forEach(remove)
    }

    /// Everything that is waiting on the PC.
    func downloadAll() {
        let running = Set(transfers.filter { $0.direction == .download && $0.state == .active }.map(\.target))
        for file in remoteFiles where !running.contains(file.url) { download(file) }
    }

    func files(of chosen: [Transfer]) -> [URL] {
        chosen.compactMap(\.savedName).map(downloads.appendingPathComponent)
    }

    // MARK: Trying it without a PC

    func startExample() {
        guard server == nil, let address = ServerAddress(PairedPC.example) else { return }
        isExample = true
        transfers = []
        remoteFiles = Self.exampleFiles
        reach = .connected
        server = address
    }

    private static let exampleFiles = (try? JSONDecoder().decode([RemoteFile].self, from: Data(#"""
        [{"name":"Fjord.png","size":180000,"url":"file/1"},{"name":"Welcome.txt","size":60,"url":"file/2"}]
        """#.utf8))) ?? []

    private func stopExample() {
        transfers.forEach { transfer in
            if let name = transfer.savedName { try? FileManager.default.removeItem(at: downloads.appendingPathComponent(name)) }
            store.remove(transfer.id)
        }
        (isExample, server, remoteFiles, reach) = (false, nil, [], .unknown)
        progress = [:]
        reload()
    }

    private func pretend(_ transfer: Transfer) {
        var transfer = transfer
        (transfer.state, transfer.message) = (.active, nil)
        changed(transfer)
        Task {
            for step in 1...20 {
                try? await Task.sleep(for: .milliseconds(120))
                guard isExample, transfers.contains(where: { $0.id == transfer.id }) else { return }
                progress[transfer.id] = Double(step) / 20
            }
            if transfer.direction == .download {
                let file = FolderPlan.freeURL(in: downloads, name: transfer.name)
                let data = transfer.name.hasSuffix(".png") ? Self.fjord() : Data("Hello from Dropferry. Files from your PC arrive like this.\n".utf8)
                try? data.write(to: file)
                transfer.savedName = file.lastPathComponent
                remoteFiles.removeAll { $0.url == transfer.target }
            } else { try? FileManager.default.removeItem(at: store.stagedFile(transfer.id)) }
            transfer.state = .done
            changed(transfer)
        }
    }

    private static func fjord() -> Data {
        UIGraphicsImageRenderer(size: CGSize(width: 900, height: 600)).pngData { context in
            UIColor(red: 0.7, green: 0.84, blue: 0.86, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
            for (color, top) in [(UIColor(red: 0.36, green: 0.56, blue: 0.6, alpha: 1), 180.0), (UIColor(red: 0.11, green: 0.4, blue: 0.47, alpha: 1), 400.0)] {
                let path = UIBezierPath()
                path.move(to: CGPoint(x: 0, y: 600))
                for x in stride(from: 0.0, through: 900, by: 150) {
                    path.addLine(to: CGPoint(x: x, y: top == 400 ? top : top + (Int(x) % 300 == 0 ? 90 : 0)))
                }
                path.addLine(to: CGPoint(x: 900, y: 600))
                path.close()
                color.setFill()
                path.fill()
            }
        }
    }

    // MARK: The crossing

    /// Everything running now as one trip, for the boat.
    struct Crossing {
        var count = 0
        var sending = true
        var done = 0.0
        /// 0 is this device, 1 is the other side. Between trips the boat stays where the last one ended.
        var position = 0.0
    }

    var crossing: Crossing {
        let active = transfers.filter { $0.state == .active }
        let sending = active.isEmpty ? transfers.first { $0.state == .done }?.direction == .upload
                                     : active.contains { $0.direction == .upload }
        guard let first = active.map(\.created).min() else { return Crossing(sending: sending, position: sending ? 1 : 0) }
        let start = min(first, tripStart ?? first)
        // Files of this trip that already arrived still count, or the boat would sail backwards.
        let trip = transfers.filter { $0.created >= start && $0.state != .failed && ($0.direction == .upload) == sending }
        let total = trip.reduce(0.0) { $0 + Double(max($1.size, 1)) }
        let moved = trip.reduce(0.0) { $0 + Double(max($1.size, 1)) * ($1.state == .done ? 1 : progress[$1.id] ?? 0) }
        let done = total > 0 ? moved / total : 0
        return Crossing(count: active.filter { ($0.direction == .upload) == sending }.count, sending: sending,
                        done: done, position: sending ? done : 1 - done)
    }

    #if DEBUG
    private func testRun(_ link: String) async {
        try? await Task.sleep(for: .seconds(1))
        if let link = PairingLink(link) { await pair(link) }
        await testTrip()
    }

    /// Picks the PC from the list, as a finger would, and says yes.
    private func testNearby(_ port: String) async {
        disconnect()  // the Keychain outlives a deleted app
        try? await Task.sleep(for: .seconds(1))
        let nearby = Nearby()
        nearby.start()
        var pc: Nearby.PC?
        while pc == nil {
            try? await Task.sleep(for: .milliseconds(200))
            pc = nearby.pcs.first { String($0.place.port) == port }
        }
        connect(to: pc!.place)
        while number == nil { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(6))  // for the picture
        compared(true)
        while server == nil { try? await Task.sleep(for: .milliseconds(200)) }
        await testTrip()
    }

    /// Both ways without a PC; the build looks for the received file and the picture on screen.
    private func testExample() async {
        disconnect()
        startExample()
        let file = URL.temporaryDirectory.appending(path: "Holiday.txt")
        try? Data("ahoy".utf8).write(to: file)
        await send([file])
        downloadAll()
    }

    private func testTrip() async {
        let file = URL.temporaryDirectory.appending(path: "From the phone.txt")
        try? Data("ahoy".utf8).write(to: file)
        await send([file])
        try? await api?.sendText("text from the phone")
        for _ in 0..<20 where remoteFiles.isEmpty {
            await refreshFiles()
            try? await Task.sleep(for: .milliseconds(300))
        }
        for file in remoteFiles { download(file) }
        for _ in 0..<60 {
            if transfers.contains(where: { $0.state == .done && Self.isForPhotos($0) }) { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        for transfer in transfers where Self.isForPhotos(transfer) { await saveToPhotos(transfer) }
    }

    private func showDemo() {
        func sample(_ direction: Transfer.Direction, _ name: String, _ size: Int64, _ state: Transfer.State) -> Transfer {
            var transfer = Transfer(direction: direction, name: name, target: "pc", size: size, sessionID: "demo")
            transfer.state = state
            return transfer
        }
        let video = sample(.upload, "Lofoten.mov", 412_000_000, .active)
        let received = [("Cabin in the snow.jpg", 3_800_000), ("Contract.docx", 88_000), ("Aurora.mov", 96_000_000)].map { name, size in
            var file = sample(.download, name, Int64(size), .done)
            file.savedName = name
            return file
        }
        transfers = [video] + received + [sample(.upload, "Recipes/Waffles.pdf", 2_400_000, .done)]
        progress[video.id] = 0.62
        remoteFiles = (try? JSONDecoder().decode([RemoteFile].self, from: Data(#"[{"name":"Budget 2027.xlsx","size":46000,"url":"file/1"}]"#.utf8))) ?? []
        reach = .connected
    }
    #endif
}
