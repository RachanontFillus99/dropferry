import Network
import Observation
import PocketDropCore

/// PCs on this network that are waiting to be connected. The list is only a hint about where to knock: anybody on
/// the network can put a name in it. The number on both screens shows whether it is really that PC.
@MainActor @Observable
final class Nearby {
    struct PC: Identifiable, Equatable {
        let name: String, place: PCPlace
        var id: String { name }
    }

    private(set) var pcs: [PC] = []
    @ObservationIgnored private var browser: NWBrowser?

    func start() {
        stop()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_dropferry._tcp", domain: "local."), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let found = results.compactMap { result -> PC? in
                guard case .service(let name, _, _, _) = result.endpoint, case .bonjour(let text) = result.metadata,
                      let place = PCPlace(hosts: text["h"] ?? "", port: text["p"] ?? "") else { return nil }
                return PC(name: String(name.filter { !$0.isNewline }.prefix(40)), place: place)
            }
            Task { @MainActor in self?.pcs = Array(found.sorted { $0.name < $1.name }.prefix(10)) }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    func stop() {
        browser?.cancel()
        browser = nil
        pcs = []
    }
}
