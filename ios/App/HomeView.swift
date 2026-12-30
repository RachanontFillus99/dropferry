import PhotosUI
import PocketDropCore
import SwiftUI
import UniformTypeIdentifiers

/// The one main screen: the crossing on top, what to send below it, then what is waiting and what happened.
struct HomeView: View {
    @Environment(TransferCenter.self) private var center
    @Environment(\.horizontalSizeClass) private var width
    @State private var showingSettings = false
    @State private var writing = false
    @State private var dropping = false
    @State private var loading = false

    var body: some View {
        VStack(spacing: 0) {
            CrossingView(loading: loading) { showingSettings = true }
            ScrollView {
                Group {
                    if width == .regular {
                        HStack(alignment: .top, spacing: 24) {
                            SendPanel(writing: $writing, loading: $loading)
                            VStack(spacing: 28) { WaitingPanel(); ActivityPanel() }
                        }
                    } else {
                        VStack(spacing: 28) {
                            SendPanel(writing: $writing, loading: $loading)
                            WaitingPanel()
                            ActivityPanel()
                        }
                    }
                }
                .padding(20)
                .frame(maxWidth: 1100)
                .frame(maxWidth: .infinity)
            }
            .refreshable { await center.refreshFiles() }
        }
        .foregroundStyle(Theme.ink)
        .background(Theme.ground.ignoresSafeArea())
        .onDrop(of: [.item, .url], isTargeted: $dropping) { providers in
            Task { await drop(providers) }
            return true
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.orange, lineWidth: 5).padding(6).allowsHitTesting(false)
            }
        }
        .sheet(isPresented: $showingSettings) { SettingsView() }
        .sheet(isPresented: $writing) { TextSheet().presentationDetents([.medium, .large]) }
        .task {
            #if DEBUG
            showingSettings = ProcessInfo.processInfo.environment["DEMO_SCREEN"] == "settings"
            #endif
            while !Task.isCancelled {
                await center.refreshFiles()
                try? await Task.sleep(for: .seconds(4))
            }
        }
    }

    /// Files, folders and photos dragged in from another app are sent; a dragged link or text opens the text sheet.
    private func drop(_ providers: [NSItemProvider]) async {
        loading = true
        var urls: [URL] = [], failed = 0
        for provider in providers {
            if let text = await provider.droppedText() {
                center.draft = text
                writing = true
            } else if let url = await provider.droppedFile() {
                urls.append(url)
            } else { failed += 1 }
        }
        loading = false
        await center.send(urls, removeAfterwards: true)
        if failed > 0 { center.error = "Dropped items that could not be loaded: \(failed)" }
    }
}

/// The fjord, with this device on the left shore and the PC (or another device) on the right one.
struct CrossingView: View {
    @Environment(TransferCenter.self) private var center
    let loading: Bool
    let openSettings: () -> Void

    var body: some View {
        @Bindable var center = center
        let crossing = center.crossing
        ZStack(alignment: .top) {
            FerryScene(position: crossing.position, moving: crossing.count > 0)
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Text("Dropferry").font(.sign(.title2)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button(action: openSettings) {
                        Image(systemName: "slider.horizontal.3").font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).accessibilityLabel("Settings")
                }
                status(crossing).padding(.top, 2)
                Spacer(minLength: 0)
                HStack(alignment: .firstTextBaseline) {
                    Text(SharedConfig.deviceName)
                    Spacer()
                    Menu {
                        Picker("Send to", selection: $center.destination) {
                            ForEach(["pc"] + center.devices, id: \.self) {
                                Text(SharedConfig.destinationName($0)).tag($0)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Text(SharedConfig.destinationName(center.destination))
                            Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.bold))
                        }
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Send to \(SharedConfig.destinationName(center.destination))")
                }
                .font(.sign(.subheadline)).foregroundStyle(.white).lineLimit(1)
            }
            .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 4)
        }
        .frame(height: 280)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)  // the picture has a fixed height
    }

    @ViewBuilder private func status(_ crossing: TransferCenter.Crossing) -> some View {
        let files = crossing.count == 1 ? "1 file" : "\(crossing.count) files"
        if crossing.count > 0 {
            line("\(crossing.sending ? "Sending" : "Receiving") \(files)", "\(Int(crossing.done * 100))%")
        } else if center.preparing || loading {
            line("Preparing files…", nil)
        } else {
            switch center.reach {
            case .unknown: line("Looking for your PC…", nil)
            case .connected: line(center.isExample ? "Trying it without a PC" : "Connected",
                                  center.isExample ? "Nothing leaves this device. Settings ends it." : nil)
            case .failed(let why): line("Can't reach your PC", "\(center.server?.pc == nil ? "Check that Tailscale is on." : "Use the same network as the PC, and keep Dropferry open there.") \(why)")
            }
        }
    }

    private func line(_ title: String, _ detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.body.weight(.semibold))
            if let detail { Text(detail).font(.subheadline).monospacedDigit().lineLimit(2) }
        }
        .accessibilityElement(children: .combine)
    }
}

struct SendPanel: View {
    @Environment(TransferCenter.self) private var center
    @Environment(\.dynamicTypeSize) private var typeSize
    @Binding var writing: Bool
    @Binding var loading: Bool
    @State private var photos: [PhotosPickerItem] = []
    @State private var pickingFiles = false
    @State private var pickingFolder = false

    var body: some View {
        let small = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        VStack(alignment: .leading, spacing: 10) {
            PhotosPicker(selection: $photos, matching: .any(of: [.images, .videos])) {
                HStack(spacing: 14) {
                    Image(systemName: "photo.on.rectangle.angled").font(.title2)
                    Text("Send photos or videos").font(.title3.weight(.bold))
                    Spacer(minLength: 0)
                }.frame(minHeight: 48)
            }
            .buttonStyle(BlockButtonStyle())
            small {
                Button { pickingFiles = true } label: { tile("Files", "doc.fill") }
                    .keyboardShortcut("o")
                    .fileImporter(isPresented: $pickingFiles, allowedContentTypes: [.item],
                                  allowsMultipleSelection: true, onCompletion: picked)
                Button { pickingFolder = true } label: { tile("Folder", "folder.fill") }
                    .fileImporter(isPresented: $pickingFolder, allowedContentTypes: [.folder],
                                  allowsMultipleSelection: false, onCompletion: picked)
                Button { writing = true } label: { tile("Text", "text.quote") }
            }
            .buttonStyle(BlockButtonStyle(kind: .plain))
            Text("Files keep sending when you leave the app. Swiping it away in the app switcher stops them.")
                .font(.footnote).foregroundStyle(Theme.quiet).padding(.top, 4)
        }
        .onChange(of: photos) { Task { await sendPhotos() } }
    }

    private func tile(_ name: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: symbol).font(.title3).foregroundStyle(Theme.link).frame(height: 24)
            Text(name).lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func picked(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls): Task { await center.send(urls) }
        case .failure(let error): center.error = error.localizedDescription
        }
    }

    private func sendPhotos() async {
        guard !photos.isEmpty else { return }
        let items = photos
        photos = []
        loading = true
        var urls: [URL] = [], failed = 0
        for item in items {
            if let media = try? await item.loadTransferable(type: PickedMedia.self) { urls.append(media.url) } else { failed += 1 }
        }
        loading = false
        await center.send(urls, removeAfterwards: true)
        if failed > 0 { center.error = "Photos or videos that could not be loaded: \(failed)" }
    }
}

struct WaitingPanel: View {
    @Environment(TransferCenter.self) private var center
    @State private var deleting: RemoteFile?

    var body: some View {
        Panel(title: "Waiting on the PC") {
            if center.remoteFiles.isEmpty {
                Text(center.server?.pc == nil ? "Nothing yet. On the PC, right-click a file and choose Send to > PocketDrop."
                     : "Nothing yet. On the PC, drop a file in the Dropferry window.")
                    .font(.subheadline).foregroundStyle(Theme.quiet).padding(16)
            }
            ForEach(center.remoteFiles) { file in
                if file != center.remoteFiles.first { RowLine() }
                HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(file.name).lineLimit(2)
                        Text(file.size.asFileSize).font(.footnote).foregroundStyle(Theme.quiet)
                    }
                    Spacer(minLength: 8)
                    RowButton("Delete \(file.name)", "trash", Theme.quiet) { deleting = file }
                    RowButton("Download \(file.name)", "arrow.down.to.line", Theme.link) { center.download(file) }
                }
                .padding(.leading, 16).padding(.trailing, 6).padding(.vertical, 8)
            }
            if center.remoteFiles.count > 1 {
                RowLine()
                Button("Download all") { center.downloadAll() }
                    .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.link)
                    .frame(maxWidth: .infinity, minHeight: 48)
            }
        }
        .alert("Delete this file from the PC's outbox?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
               presenting: deleting) { file in
            Button("Delete", role: .destructive) { Task { await center.delete(file) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text($0.name) }
    }
}

struct ActivityPanel: View {
    @Environment(TransferCenter.self) private var center
    @State private var filter = Filter.all
    @State private var choosing = false
    @State private var chosen: Set<UUID> = []
    @State private var asking = false

    enum Filter: String, CaseIterable {
        case all = "Everything", received = "Received", sent = "Sent", media = "Photos and videos", failed = "Failed"

        @MainActor func shows(_ transfer: Transfer) -> Bool {
            switch self {
            case .all: true
            case .received: transfer.direction == .download
            case .sent: transfer.direction == .upload
            case .media: TransferCenter.isForPhotos(transfer)
            case .failed: transfer.state == .failed
            }
        }
    }

    var body: some View {
        if !center.transfers.isEmpty {
            let shown = center.transfers.filter(filter.shows)
            // Only what can be seen, so that nothing hidden by the filter is deleted.
            let picked = shown.filter { chosen.contains($0.id) }
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 18) {
                    Text("Sent and received").font(.sign(.headline)).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    Menu {
                        Picker("Show", selection: $filter) { ForEach(Filter.allCases, id: \.self) { Text($0.rawValue) } }
                    } label: {
                        Image(systemName: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .font(.title3).frame(minWidth: 44, minHeight: 44)
                    }
                    .accessibilityLabel("Filter: \(filter.rawValue)")
                    Button(choosing ? "Done" : "Select") { choosing.toggle(); chosen = [] }.frame(minHeight: 44)
                }
                .buttonStyle(.plain).font(.subheadline.weight(.semibold)).tint(Theme.link)
                if choosing { actions(shown, picked) }
                Panel(title: nil) {
                    if shown.isEmpty {
                        Text("Nothing here with this filter.").font(.subheadline).foregroundStyle(Theme.quiet).padding(16)
                    }
                    ForEach(shown) { transfer in
                        if transfer.id != shown.first?.id { RowLine() }
                        if choosing { choice(transfer) } else {
                            TransferRow(transfer: transfer, progress: center.progress[transfer.id])
                        }
                    }
                }
                if !choosing, center.transfers.contains(where: { $0.state == .done }) {
                    Button("Clear finished") { center.clearFinished() }
                        .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.link)
                        .frame(minHeight: 44)
                }
            }
            .alert(picked.count == 1 ? "Delete 1 file?" : "Delete \(picked.count) files?", isPresented: $asking) {
                Button("Delete", role: .destructive) {
                    for transfer in picked { center.deleteReceived(transfer) }
                    chosen = []
                }
                Button("Cancel", role: .cancel) {}
            } message: { Text("Received files are deleted from this \(SharedConfig.deviceKind). Sent files only leave this list.") }
            .onChange(of: center.transfers.isEmpty) { choosing = false }
            #if DEBUG
            .task {
                guard ProcessInfo.processInfo.environment["DEMO_SCREEN"] == "select" else { return }
                choosing = true
                chosen = Set(center.transfers.filter { $0.savedName != nil }.map(\.id))
            }
            #endif
        }
    }

    private func actions(_ shown: [Transfer], _ picked: [Transfer]) -> some View {
        let media = picked.filter { TransferCenter.isForPhotos($0) && !center.inPhotos.contains($0.id) }
        let files = center.files(of: picked)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(picked.isEmpty ? "Choose files" : "\(picked.count) selected").monospacedDigit()
                Spacer(minLength: 0)
                Button(picked.count == shown.count ? "Select none" : "Select all") {
                    chosen = picked.count == shown.count ? [] : Set(shown.map(\.id))
                }.foregroundStyle(Theme.link).frame(minHeight: 44)
            }
            HStack(spacing: 20) {
                Button("Save to Photos") { Task { for transfer in media { await center.saveToPhotos(transfer) } } }
                    .disabled(media.isEmpty).foregroundStyle(media.isEmpty ? Theme.quiet : Theme.link)
                ShareLink(items: files) { Text("Share") }
                    .disabled(files.isEmpty).foregroundStyle(files.isEmpty ? Theme.quiet : Theme.link)
                Button("Delete") { asking = true }
                    .disabled(picked.isEmpty).foregroundStyle(picked.isEmpty ? Theme.quiet : Theme.bad)
            }.lineLimit(1).frame(minHeight: 44)
        }
        .buttonStyle(.plain).font(.subheadline.weight(.semibold))
        .padding(.horizontal, 16).padding(.vertical, 4)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
    }

    private func choice(_ transfer: Transfer) -> some View {
        let on = chosen.contains(transfer.id)
        return Button { if on { chosen.remove(transfer.id) } else { chosen.insert(transfer.id) } } label: {
            HStack(spacing: 12) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.title3).foregroundStyle(on ? Theme.orange : Theme.quiet)
                VStack(alignment: .leading, spacing: 4) {
                    Text(transfer.name).lineLimit(2).multilineTextAlignment(.leading)
                    Text("\(transfer.direction == .upload ? "Sent" : "Received") · \(transfer.size.asFileSize)")
                        .font(.footnote).foregroundStyle(Theme.quiet)
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, 16).padding(.vertical, 10).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }
}

struct TransferRow: View {
    @Environment(TransferCenter.self) private var center
    let transfer: Transfer
    let progress: Double?
    @State private var asking = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: transfer.direction == .upload ? "arrow.up.right" : "arrow.down.left")
                .font(.footnote.weight(.bold)).foregroundStyle(Theme.quiet).padding(.top, 14)
                .accessibilityLabel(transfer.direction == .upload ? "Sent" : "Received")
            VStack(alignment: .leading, spacing: 6) {
                Text(transfer.name).lineLimit(2)
                switch transfer.state {
                case .active:
                    ProgressView(value: progress ?? 0).tint(Theme.orange)
                    detail(progress == nil ? "Waiting" : "\(Int((progress ?? 0) * 100))%")
                case .done:
                    detail("Done")
                    if let saved = transfer.savedName {
                        let file = center.downloads.appendingPathComponent(saved)
                        let media = TransferCenter.isForPhotos(transfer)
                        HStack(spacing: 18) {
                            if media {
                                if center.inPhotos.contains(transfer.id) {
                                    Text("Saved").foregroundStyle(Theme.quiet).accessibilityLabel("Saved in Photos")
                                } else {
                                    Button(TransferCenter.isVideo(transfer) ? "Save video" : "Save photo") { Task { await center.saveToPhotos(transfer) } }.foregroundStyle(Theme.link)
                                }
                            }
                            ShareLink(item: file) { Text(media ? "Share" : "Open or save") }.foregroundStyle(Theme.link)
                                .onDrag { NSItemProvider(contentsOf: file) ?? NSItemProvider() }  // into Files, Mail…
                            Button("Delete") { asking = true }.foregroundStyle(Theme.bad)
                        }
                        .buttonStyle(.plain).font(.subheadline.weight(.semibold)).lineLimit(1).fixedSize().frame(minHeight: 36)
                        .alert("Delete this file from this \(SharedConfig.deviceKind)?", isPresented: $asking) {
                            Button("Delete", role: .destructive) { center.deleteReceived(transfer) }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text(transfer.name) }
                    }
                case .failed:
                    Text(transfer.message ?? "Failed").font(.footnote).foregroundStyle(Theme.bad)
                    Button("Try again") { center.retry(transfer) }
                        .buttonStyle(.plain).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.link).frame(minHeight: 36)
                }
            }
            .padding(.vertical, 10)
            Spacer(minLength: 0)
            RowButton(transfer.state == .active ? "Cancel \(transfer.name)" : "Remove \(transfer.name) from the list",
                      "xmark", Theme.quiet) { center.remove(transfer) }
        }
        .padding(.leading, 16).padding(.trailing, 6)
    }

    private func detail(_ state: String) -> some View {
        let target = transfer.direction == .upload ? " · to \(SharedConfig.destinationName(transfer.target))" : ""
        return Text("\(state) · \(transfer.size.asFileSize)\(target)").font(.footnote).monospacedDigit().foregroundStyle(Theme.quiet)
    }
}

struct RowButton: View {
    let label: String, symbol: String, color: Color, action: () -> Void
    init(_ label: String, _ symbol: String, _ color: Color, action: @escaping () -> Void) {
        (self.label, self.symbol, self.color, self.action) = (label, symbol, color, action)
    }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(color)
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityLabel(label)
    }
}

struct TextSheet: View {
    @Environment(TransferCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var sending = false
    @State private var problem: String?

    var body: some View {
        @Bindable var center = center
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                TextField("Type or paste text or a link", text: $center.draft, axis: .vertical)
                    .lineLimit(4...12).focused($focused).padding(16)
                    .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
                if let problem { Text(problem).font(.footnote).foregroundStyle(Theme.bad) }
                Button("Copy to the PC's clipboard") { Task { await send() } }
                    .buttonStyle(BlockButtonStyle()).disabled(center.draft.isEmpty || sending)
                    .keyboardShortcut(.return, modifiers: .command)
                Spacer(minLength: 0)
            }
            .padding(20)
            .foregroundStyle(Theme.ink)
            .themedSheet("Text or link") { dismiss() }
        }
        .onAppear { focused = true }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        do {
            try await center.api?.sendText(center.draft)  // no api: only trying the app
            center.draft = ""
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}

extension Int64 {
    var asFileSize: String { ByteCountFormatter.string(fromByteCount: self, countStyle: .file) }
}
