import Foundation
import PocketDropCore
import Security
import UIKit

/// What the app and the share extension both need. The address holds the secret token, so it lives
/// in the Keychain; the rest is in the App Group's defaults.
enum SharedConfig {
    static let group = Bundle.main.object(forInfoDictionaryKey: "AppGroupID") as? String ?? ""
    static let website = URL(string: "https://dropferry.fillus.no")!
    static let defaults = UserDefaults(suiteName: group) ?? .standard

    static let container: URL = {
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else {
            fatalError("App Group \(group) is missing from the signing profile")
        }
        return url
    }()

    /// "iPhone" or "iPad".
    @MainActor static var deviceKind: String { UIDevice.current.model }

    @MainActor static var deviceName: String {
        get { defaults.string(forKey: "deviceName") ?? deviceKind }
        set { defaults.set(String(newValue.trimmingCharacters(in: .whitespacesAndNewlines).prefix(40)), forKey: "deviceName") }
    }

    /// Other devices the PC knows, kept so the share sheet can show them at once.
    static var knownDevices: [String] {
        get { defaults.stringArray(forKey: "knownDevices") ?? [] }
        set { defaults.set(newValue, forKey: "knownDevices") }
    }

    static func destinationName(_ destination: String) -> String { destination == "pc" ? "PC" : destination }

    /// A session identifier may be used by one process at a time, so each share gets its own.
    static func sessionConfiguration(_ identifier: String) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sharedContainerIdentifier = group
        configuration.sessionSendsLaunchEvents = true
        configuration.isDiscretionary = false
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        return configuration
    }

    // On iOS an App Group also works as a Keychain access group.
    private static var keychainItem: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "PocketDrop", kSecAttrAccount: "server",
         kSecAttrAccessGroup: group]
    }

    static func loadServer() -> ServerAddress? {
        var query = keychainItem
        query[kSecReturnData] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return ServerAddress(stored: data)
    }

    /// Returns false if the Keychain refused.
    static func saveServer(_ server: ServerAddress?) -> Bool {
        let status = SecItemDelete(keychainItem as CFDictionary)
        guard let server else { return status == errSecSuccess || status == errSecItemNotFound }
        var item = keychainItem
        item[kSecValueData] = server.stored
        // Background transfers can finish while the phone is locked.
        item[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }
}
