import AppIntents
import Foundation

/// For Shortcuts, Siri, the Action button and Home Screen icons made with Shortcuts.
struct SendFilesIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Files to PC"
    static let description = IntentDescription("Sends photos, videos or files to the PC connected in Dropferry.")

    @Parameter(title: "Files", supportedTypeIdentifiers: ["public.item"])
    var files: [IntentFile]

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$files) to PC") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard TransferCenter.shared.server != nil else { throw IntentProblem.notConnected }
        var urls: [URL] = []
        for file in files {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let name = (file.filename as NSString).lastPathComponent
            let copy = folder.appendingPathComponent(name.isEmpty ? "file" : name)
            if let original = file.fileURL {
                let scoped = original.startAccessingSecurityScopedResource()
                defer { if scoped { original.stopAccessingSecurityScopedResource() } }
                try FileManager.default.copyItem(at: original, to: copy)
            } else {
                try file.data.write(to: copy)
            }
            urls.append(copy)
        }
        await TransferCenter.shared.send(urls, removeAfterwards: true)
        return .result(dialog: urls.count == 1 ? "Sending 1 file" : "Sending \(urls.count) files")
    }
}

struct SendTextIntent: AppIntent {
    static let title: LocalizedStringResource = "Send Text to PC Clipboard"
    static let description = IntentDescription("Puts text or a link on the clipboard of the PC connected in Dropferry.")

    @Parameter(title: "Text", inputOptions: String.IntentInputOptions(multiline: true))
    var text: String

    static var parameterSummary: some ParameterSummary { Summary("Send \(\.$text) to the PC clipboard") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard let api = TransferCenter.shared.api else { throw IntentProblem.notConnected }
        try await api.sendText(text)
        return .result(dialog: "It is on the PC clipboard")
    }
}

enum IntentProblem: Error, CustomLocalizedStringResourceConvertible {
    case notConnected
    var localizedStringResource: LocalizedStringResource { "Connect a PC in Dropferry first." }
}

struct DropferryShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: SendTextIntent(), phrases: ["Send text with \(.applicationName)"],
                    shortTitle: "Text to PC", systemImageName: "text.quote")
        AppShortcut(intent: SendFilesIntent(), phrases: ["Send files with \(.applicationName)"],
                    shortTitle: "Files to PC", systemImageName: "doc.fill")
    }
}
