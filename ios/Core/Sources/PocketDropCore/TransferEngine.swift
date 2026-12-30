import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Runs transfers on one URLSession. With a background configuration iOS does the transfer in
/// another process, so it goes on while the app is suspended or closed by the system.
public final class TransferEngine: NSObject, @unchecked Sendable {
    public let sessionID: String
    private let store: TransferStore
    private let downloads: URL
    private let fingerprint: @Sendable () -> String?
    private var session: URLSession!

    /// All three are called on a private queue.
    public var onProgress: (@Sendable (UUID, Double) -> Void)?
    public var onChange: (@Sendable (Transfer) -> Void)?
    public var onEventsDelivered: (@Sendable (String) -> Void)?

    /// `fingerprint` gives the certificate of the paired PC, or nil for normal web certificates.
    public init(sessionID: String, configuration: URLSessionConfiguration, store: TransferStore, downloads: URL,
                fingerprint: @escaping @Sendable () -> String? = { nil }) {
        self.fingerprint = fingerprint
        self.sessionID = sessionID
        self.store = store
        self.downloads = downloads
        super.init()
        // server.py picks free file names without locking, so it gets one file at a time.
        configuration.httpMaximumConnectionsPerHost = fingerprint() == nil ? 1 : 3
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    /// Starts, or starts again, a transfer that is already saved in the store.
    public func start(_ transfer: Transfer, server: ServerAddress, device: String) throws {
        var transfer = transfer
        transfer.sessionID = sessionID
        transfer.state = .active
        transfer.message = nil
        let task: URLSessionTask
        switch transfer.direction {
        case .upload:
            guard let request = server.upload(name: transfer.name, to: transfer.target, device: device) else {
                throw PocketDropError.badAddress
            }
            task = session.uploadTask(with: request, fromFile: store.stagedFile(transfer.id))
        case .download:
            guard let request = server.file(transfer.target, device: device) else {
                throw PocketDropError.badAddress
            }
            task = session.downloadTask(with: request)
        }
        task.taskDescription = transfer.id.uuidString
        try store.save(transfer)  // before resume, so a fast finish is not overwritten
        onChange?(transfer)
        task.resume()
    }

    public func cancel(_ id: UUID) {
        store.remove(id)
        session.getAllTasks { tasks in
            tasks.first { $0.taskDescription == id.uuidString }?.cancel()
        }
    }

    /// Marks transfers that iOS no longer knows about (for example after a force quit) as failed.
    public func reconcile(olderThan age: TimeInterval = 60) {
        session.getAllTasks { [self] tasks in
            let alive = Set(tasks.compactMap(\.taskDescription))
            for transfer in store.all() where transfer.sessionID == sessionID && transfer.state == .active
                && !alive.contains(transfer.id.uuidString) && transfer.created.timeIntervalSinceNow < -age {
                finish(transfer, error: "Interrupted. Tap Try again.")
            }
        }
    }

    /// Lets go of the session without stopping what is already running.
    public func finishAndInvalidate() { session.finishTasksAndInvalidate() }

    private func transfer(for task: URLSessionTask) -> Transfer? {
        task.taskDescription.flatMap(UUID.init(uuidString:)).flatMap(store.load)
    }

    private func finish(_ transfer: Transfer, error: String?) {
        var transfer = transfer
        transfer.state = error == nil ? .done : .failed
        transfer.message = error
        try? store.save(transfer)
        if error == nil { try? FileManager.default.removeItem(at: store.stagedFile(transfer.id)) }
        onChange?(transfer)
    }
}

extension TransferEngine: URLSessionDataDelegate, URLSessionDownloadDelegate {
    public func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                           totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)), totalBytesExpectedToSend > 0 else { return }
        onProgress?(id, Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                           totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = downloadTask.taskDescription.flatMap(UUID.init(uuidString:)), totalBytesExpectedToWrite > 0 else { return }
        onProgress?(id, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    /// The temporary file is gone when this returns, so it is moved right here.
    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard (downloadTask.response as? HTTPURLResponse)?.statusCode == 200,
              var transfer = transfer(for: downloadTask) else { return }
        do {
            try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
            let target = FolderPlan.freeURL(in: downloads, name: transfer.name)
            try FileManager.default.moveItem(at: location, to: target)
            transfer.savedName = target.lastPathComponent
        } catch {
            transfer.message = error.localizedDescription
        }
        try? store.save(transfer)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let transfer = transfer(for: task) else { return }  // cancelled and removed
        if let error {
            // Only the certificate check cancels a transfer that is still in the store.
            let refused = (error as? URLError)?.code == .cancelled && fingerprint() != nil
            return finish(transfer, error: (refused ? PocketDropError.wrongPC : error).localizedDescription)
        }
        do {
            let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
            try PocketDropError.check(status, expected: transfer.direction == .upload ? 201 : 200)
        } catch {
            return finish(transfer, error: error.localizedDescription)
        }
        if transfer.direction == .download, transfer.savedName == nil {
            return finish(transfer, error: transfer.message ?? "The file could not be saved")
        }
        finish(transfer, error: nil)
    }

    #if canImport(Security)
    public func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let (answer, credential) = Pin.answer(challenge, fingerprint: fingerprint())
        completionHandler(answer, credential)
    }
    #endif

    #if !canImport(FoundationNetworking)
    public func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        onEventsDelivered?(sessionID)
    }
    #endif
}
