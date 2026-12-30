import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A photo or video as a file with its original name, without loading it into memory.
struct PickedMedia: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { try PickedMedia(copying: $0.file) }
        FileRepresentation(importedContentType: .image) { try PickedMedia(copying: $0.file) }
    }

    init(copying file: URL) throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appendingPathComponent(file.lastPathComponent)
        try FileManager.default.copyItem(at: file, to: url)
    }
}

extension NSItemProvider {
    /// The link or text, or nil if this is a file (a text file has a name, dragged text has none).
    @MainActor func droppedText() async -> String? {
        let types = registeredTypeIdentifiers.compactMap { UTType($0) }
        guard let first = types.first else { return nil }
        if first.conforms(to: .url), !first.conforms(to: .fileURL), canLoadObject(ofClass: URL.self) {
            return await withCheckedContinuation { result in
                _ = loadObject(ofClass: URL.self) { url, _ in result.resume(returning: url?.absoluteString) }
            }
        }
        guard first.conforms(to: .text), suggestedName == nil, canLoadObject(ofClass: String.self) else { return nil }
        return await withCheckedContinuation { result in
            _ = loadObject(ofClass: String.self) { text, _ in result.resume(returning: text) }
        }
    }

    /// Copies the file or folder to a temporary folder of its own; the original is gone when the callback returns.
    @MainActor func droppedFile() async -> URL? {
        let types = registeredTypeIdentifiers.compactMap { UTType($0) }
        guard let type = types.first(where: { $0.conforms(to: .data) || $0.conforms(to: .directory) }) else { return nil }
        return await withCheckedContinuation { result in
            _ = loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                result.resume(returning: url.flatMap { try? PickedMedia(copying: $0).url })
            }
        }
    }
}
