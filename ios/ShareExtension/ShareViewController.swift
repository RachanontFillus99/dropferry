import PocketDropCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let model = ShareModel(providers: items.flatMap { $0.attachments ?? [] }) { [weak self] sent in
            if sent {
                self?.extensionContext?.completeRequest(returningItems: nil)
            } else {
                self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
            }
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        // The PC itself was tapped in the share sheet, so there is nothing left to choose.
        if ShareSuggestion.isChosen(extensionContext?.intent, for: model.server) { Task { await model.send() } }
    }
}

@MainActor
@Observable
final class ShareModel {
    enum Phase: Equatable { case ready, working, sent, failed(String) }

    let providers: [NSItemProvider]
    let server = SharedConfig.loadServer()
    var destination = "pc"
    private(set) var phase = Phase.ready
    @ObservationIgnored private let close: (Bool) -> Void
    @ObservationIgnored private var engine: TransferEngine?

    init(providers: [NSItemProvider], close: @escaping (Bool) -> Void) {
        self.providers = providers
        self.close = close
    }

    func cancel() { close(false) }

    func send() async {
        guard let server else { return }
        phase = .working
        do {
            try await send(to: server)
            ShareSuggestion.offer(server)
            phase = .sent
            try? await Task.sleep(for: .milliseconds(700))
            close(true)
        } catch {
            phase = .failed(error.localizedDescription)
        }
    }

    private func send(to server: ServerAddress) async throws {
        let device = SharedConfig.deviceName
        let store = try TransferStore(root: SharedConfig.container)
        let sessionID = "\(Bundle.main.bundleIdentifier ?? "share").\(UUID().uuidString)"
        let box = StagerBox(Stager(store: store, destination: destination, sessionID: sessionID))
        var staged: [Transfer] = []
        var texts: [String] = []
        do {
            for provider in providers {
                switch try await provider.load(into: box) {
                case .files(let transfers): staged += transfers
                case .text(let text): texts.append(text)
                }
            }
            if staged.isEmpty && texts.isEmpty { throw PocketDropError.noFiles }
            // Text shared next to a file is only its caption; text alone goes to the PC clipboard.
            if staged.isEmpty {
                try await PocketDropAPI(server: server, device: device).sendText(texts.joined(separator: "\n"))
                return
            }
        } catch {
            staged.forEach { store.remove($0.id) }
            throw error
        }
        // From here iOS owns the transfers; they go on after the share sheet closes.
        let engine = TransferEngine(sessionID: sessionID, configuration: SharedConfig.sessionConfiguration(sessionID),
                                    store: store, downloads: SharedConfig.container,
                                    fingerprint: { server.pc?.fingerprint })
        self.engine = engine
        for transfer in staged { try engine.start(transfer, server: server, device: device) }
    }
}

/// Item providers call back on their own queues, so staging is serialized here.
final class StagerBox: @unchecked Sendable {
    private var stager: Stager
    private let lock = NSLock()
    init(_ stager: Stager) { self.stager = stager }
    func stage(_ url: URL) throws -> [Transfer] {
        lock.lock()
        defer { lock.unlock() }
        return try stager.stage(url)
    }
}

enum SharedItem { case files([Transfer]), text(String) }

extension NSItemProvider {
    func load(into stager: StagerBox) async throws -> SharedItem {
        let types = registeredTypeIdentifiers.compactMap { UTType($0) }
        if hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = try await loadURL(UTType.fileURL) {
            return .files(try await Task.detached { try stager.stage(url) }.value)
        }
        if let type = types.first(where: { $0.conforms(to: .data) && !$0.conforms(to: .text) && !$0.conforms(to: .url) }) {
            return .files(try await loadFile(type, into: stager))
        }
        if hasItemConformingToTypeIdentifier(UTType.url.identifier), let url = try await loadURL(UTType.url) {
            return .text(url.absoluteString)
        }
        if hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let item = try await loadItem(forTypeIdentifier: UTType.plainText.identifier)
            if let text = item as? String { return .text(text) }
            if let data = item as? Data { return .text(String(decoding: data, as: UTF8.self)) }
            if let url = item as? URL { return .files(try stager.stage(url)) }
        }
        guard let type = types.first else { throw PocketDropError.noFiles }
        return .files(try await loadFile(type, into: stager))
    }

    private func loadURL(_ type: UTType) async throws -> URL? {
        let item = try await loadItem(forTypeIdentifier: type.identifier)
        return item as? URL ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
    }

    /// The file is deleted when the callback returns, so it is copied inside the callback.
    private func loadFile(_ type: UTType, into stager: StagerBox) async throws -> [Transfer] {
        try await withCheckedThrowingContinuation { continuation in
            _ = loadFileRepresentation(forTypeIdentifier: type.identifier) { url, error in
                continuation.resume(with: Result {
                    guard let url else { throw error ?? PocketDropError.noFiles }
                    return try stager.stage(url)
                })
            }
        }
    }
}

struct ShareView: View {
    @Bindable var model: ShareModel
    private var busy: Bool { model.phase == .working || model.phase == .sent }

    var body: some View {
        VStack(spacing: 0) {
            FerryScene(position: model.phase == .sent ? 1 : 0, moving: busy)
                .frame(height: 170)
                .overlay(alignment: .top) {
                    HStack {
                        Text("Dropferry").font(.sign(.title3))
                        Spacer()
                        Button("Cancel") { model.cancel() }.disabled(busy).frame(minHeight: 44)
                    }
                    .foregroundStyle(Theme.ink).padding(.horizontal, 20).padding(.top, 8)
                }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if model.server == nil {
                        Text("Not connected to a PC yet. Open Dropferry and scan the QR code first.")
                    } else {
                        if !SharedConfig.knownDevices.isEmpty {
                            Panel {
                                HStack {
                                    Text("Send to")
                                    Spacer()
                                    Picker("Send to", selection: $model.destination) {
                                        ForEach(["pc"] + SharedConfig.knownDevices, id: \.self) {
                                            Text(SharedConfig.destinationName($0)).tag($0)
                                        }
                                    }.labelsHidden().tint(Theme.link)
                                }.padding(.horizontal, 16).padding(.vertical, 8)
                            }
                        }
                        status
                        Button(sendTitle) { Task { await model.send() } }
                            .buttonStyle(BlockButtonStyle()).disabled(busy)
                        Text("Text and links always go to the PC clipboard.").font(.footnote).foregroundStyle(Theme.quiet)
                    }
                }
                .foregroundStyle(Theme.ink).padding(20)
            }
        }
        .background(Theme.ground.ignoresSafeArea())
    }

    private var sendTitle: String {
        model.providers.count == 1 ? "Send 1 item" : "Send \(model.providers.count) items"
    }

    @ViewBuilder private var status: some View {
        switch model.phase {
        case .ready: EmptyView()
        case .working: HStack(spacing: 10) { ProgressView(); Text("Preparing files…") }
        case .sent: Label("Done. Files keep sending in the background.", systemImage: "checkmark")
        case .failed(let message): Text(message).foregroundStyle(Theme.bad)
        }
    }
}
