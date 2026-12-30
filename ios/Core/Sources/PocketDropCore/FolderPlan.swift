import Foundation

public enum FolderPlan {
    /// Apple advises against thousands of background tasks, so bigger folders go as one zip.
    public static let maxSeparateFiles = 300

    public struct Item: Equatable, Sendable {
        public let url: URL
        public let name: String
    }

    /// Regular files below `folder`, named "folder/sub/file". Hidden files and links are skipped.
    public static func items(in folder: URL) throws -> [Item] {
        try walk(folder, prefix: folder.lastPathComponent)
    }

    private static func walk(_ folder: URL, prefix: String) throws -> [Item] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var found: [Item] = []
        let children = try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: Array(keys))
        for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            if child.lastPathComponent.hasPrefix(".") {
                // An iCloud file that is not on the phone looks like ".name.icloud"; never drop it silently.
                if child.pathExtension == "icloud" { throw PocketDropError.notDownloaded }
                continue
            }
            let values = try child.resourceValues(forKeys: keys)
            let name = "\(prefix)/\(child.lastPathComponent)"
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                found += try walk(child, prefix: name)
            } else if values.isRegularFile == true {
                found.append(Item(url: child, name: name))
            }
        }
        return found
    }

    /// Two photos can share a name; make names unique within one batch ("a.jpg", "a (2).jpg").
    public static func uniqueName(_ name: String, taken: inout Set<String>) -> String {
        let path = name as NSString
        let ext = path.pathExtension
        var candidate = name, n = 1
        while !taken.insert(candidate.lowercased()).inserted {
            n += 1
            candidate = "\(path.deletingPathExtension) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")
        }
        return candidate
    }

    /// A free path in `folder` for a downloaded file.
    public static func freeURL(in folder: URL, name: String) -> URL {
        let last = name.replacingOccurrences(of: "\\", with: "/").split(separator: "/").last.map(String.init) ?? ""
        let clean = ["", ".", ".."].contains(last) ? "file" : last
        var taken = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.map { $0.lowercased() } ?? [])
        return folder.appendingPathComponent(uniqueName(clean, taken: &taken))
    }
}
