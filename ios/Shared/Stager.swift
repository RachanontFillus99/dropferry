import Foundation
import PocketDropCore

/// Copies picked or shared files into the container, ready for a background upload.
struct Stager {
    let store: TransferStore
    let destination: String
    let sessionID: String
    private var taken = Set<String>()

    init(store: TransferStore, destination: String, sessionID: String) {
        self.store = store
        self.destination = destination
        self.sessionID = sessionID
    }

    /// Stages one file, or everything in one folder. On an error nothing from this call is left behind.
    mutating func stage(_ url: URL) throws -> [Transfer] {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }

        guard try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            return [try copy(url, name: url.lastPathComponent)]
        }
        let items = try coordinate(url) { try FolderPlan.items(in: $0) }
        if items.isEmpty { throw PocketDropError.noFiles }
        if items.count > FolderPlan.maxSeparateFiles {
            return [try copy(url, name: url.lastPathComponent + ".zip", options: .forUploading)]
        }
        var staged: [Transfer] = []
        do {
            for item in items { staged.append(try copy(item.url, name: item.name)) }
        } catch {
            staged.forEach { store.remove($0.id) }
            throw error
        }
        return staged
    }

    private mutating func copy(_ url: URL, name: String, options: NSFileCoordinator.ReadingOptions = []) throws -> Transfer {
        let unique = FolderPlan.uniqueName(name, taken: &taken)
        return try coordinate(url, options: options) { [store, destination, sessionID] in
            try store.stageUpload($0, name: unique, to: destination, sessionID: sessionID)
        }
    }

    /// Coordinated reading downloads iCloud files first. `.forUploading` turns a folder into a zip.
    private func coordinate<T>(_ url: URL, options: NSFileCoordinator.ReadingOptions = [],
                               _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: options, error: &coordinationError) { readable in
            result = Result { try body(readable) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }
}
