import Intents
import PocketDropCore
import UIKit

/// Puts the PC in the top row of the iPhone's share sheet, where one tap sends to it. iOS decides when it shows up:
/// after a file or two have been sent. Only the PC's name goes to iOS, and it stays on this device.
enum ShareSuggestion {
    static func offer(_ server: ServerAddress) {
        guard let pc = server.pc, let id = id(server) else { return }
        let intent = INSendMessageIntent(recipients: nil, outgoingMessageType: .outgoingMessageText, content: nil,
                                         speakableGroupName: INSpeakableString(spokenPhrase: pc.name),
                                         conversationIdentifier: id, serviceName: nil, sender: nil, attachments: nil)
        if let picture { intent.setImage(INImage(imageData: picture), forParameterNamed: \.speakableGroupName) }
        INInteraction(intent: intent, response: nil).donate(completion: nil)
    }

    static func withdraw() { INInteraction.deleteAll(completion: nil) }

    /// Whether the picture that was tapped stands for the PC that is connected now, and not for an earlier one.
    static func isChosen(_ intent: INIntent?, for server: ServerAddress?) -> Bool {
        guard let chosen = (intent as? INSendMessageIntent)?.conversationIdentifier, let server else { return false }
        return chosen == id(server)
    }

    private static func id(_ server: ServerAddress) -> String? { server.pc.map { "pc-\($0.fingerprint.prefix(16))" } }

    private static let picture: Data? = {
        let side = 360.0, format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).pngData { context in
            UIColor(red: 0x1D / 255, green: 0x66 / 255, blue: 0x77 / 255, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let symbol = UIImage(systemName: "desktopcomputer", withConfiguration: UIImage.SymbolConfiguration(pointSize: 150, weight: .semibold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            guard let symbol else { return }
            symbol.draw(at: CGPoint(x: (side - symbol.size.width) / 2, y: (side - symbol.size.height) / 2))
        }
    }()
}
