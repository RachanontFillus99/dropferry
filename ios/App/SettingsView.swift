import PocketDropCore
import SwiftUI

struct SettingsView: View {
    @Environment(TransferCenter.self) private var center
    @Environment(\.dismiss) private var dismiss
    @State private var name = SharedConfig.deviceName
    @State private var asking = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Panel(title: "This device's name") {
                        TextField(SharedConfig.deviceKind, text: $name)
                            .onChange(of: name) { SharedConfig.deviceName = name }
                            .padding(16)
                    }
                    Panel(title: "PC") {
                        Text(center.server?.displayName ?? "").foregroundStyle(Theme.quiet).padding(16)
                        RowLine()
                        if center.server?.pc == nil {
                            NavigationLink { HistoryView() } label: {
                                HStack { Text("Transfer history"); Spacer(); Image(systemName: "chevron.right").font(.footnote) }
                                    .padding(16).contentShape(Rectangle())
                            }
                            RowLine()
                        }
                        Button { if center.isExample { center.disconnect() } else { asking = true } } label: {
                            Text(center.isExample ? "Stop trying" : "Disconnect").foregroundStyle(Theme.bad)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(16).contentShape(Rectangle())
                        }
                    }
                    Panel(title: "Help") {
                        link("Support", "support.html")
                        RowLine()
                        link("Privacy", "privacy.html")
                    }
                }
                .buttonStyle(.plain)
                .padding(20)
            }
            .foregroundStyle(Theme.ink)
            .themedSheet("Settings") { dismiss() }
            .alert("Disconnect from this PC?", isPresented: $asking) {
                Button("Disconnect", role: .destructive) { center.disconnect() }
                Button("Cancel", role: .cancel) {}
            } message: { Text("To use it again, connect it again on the PC.") }
        }
    }

    private func link(_ title: String, _ page: String) -> some View {
        Link(destination: SharedConfig.website.appending(path: page)) {
            HStack { Text(title); Spacer(); Image(systemName: "arrow.up.right").font(.footnote) }
                .padding(16).contentShape(Rectangle())
        }
    }
}

struct HistoryView: View {
    @Environment(TransferCenter.self) private var center
    @State private var items: [HistoryItem]?
    @State private var problem: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let problem { Text(problem).foregroundStyle(Theme.bad).padding(16) }
                if let items, items.isEmpty { Text("Nothing sent yet").foregroundStyle(Theme.quiet).padding(16) }
                ForEach(Array((items ?? []).enumerated()), id: \.offset) { index, item in
                    if index > 0 { RowLine() }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name)
                        Text("\(item.from) → \(SharedConfig.destinationName(item.to)) · \(Date(timeIntervalSince1970: Double(item.time)).formatted(date: .abbreviated, time: .shortened))")
                            .font(.footnote).foregroundStyle(Theme.quiet)
                    }.padding(16)
                }
            }
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 14))
            .padding(20)
        }
        .foregroundStyle(Theme.ink)
        .themedSheet("Transfer history")
        .task {
            do { items = try await center.api?.history() ?? [] } catch { problem = error.localizedDescription }
        }
    }
}

extension View {
    func themedSheet(_ title: String, done: (() -> Void)? = nil) -> some View {
        background(Theme.ground.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Text(title).font(.sign(.headline)).foregroundStyle(Theme.ink) }
                if let done { ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) } }
            }
            .tint(Theme.link)
    }
}
