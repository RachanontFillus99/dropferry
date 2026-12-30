import SwiftUI
import UIKit

@main
struct PocketDropApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var phase
    @State private var center = TransferCenter.shared

    var body: some Scene {
        WindowGroup {
            Group {
                if center.server == nil { SetupView() } else { HomeView() }
            }
            .environment(center)
            .alert("Failed", isPresented: Binding(get: { center.error != nil }, set: { if !$0 { center.error = nil } })) {
                Button("OK") {}
            } message: { Text(center.error ?? "") }
        }
        .onChange(of: phase, initial: true) {
            if phase == .active { center.becameActive() }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        TransferCenter.shared.connectMainSession()
        return true
    }

    /// iOS calls this when background transfers finished, also for the ones the share extension started.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        TransferCenter.shared.handleEvents(for: identifier, completion: completionHandler)
    }
}
