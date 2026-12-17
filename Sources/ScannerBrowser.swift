import Foundation
import Network
import Observation

/// Finds the scanners on the local network with Bonjour, and gives the address of the scanner to use.
@MainActor
@Observable
final class ScannerBrowser {
    /// The Bonjour names of the scanners, in alphabetical order.
    private(set) var names: [String] = []
    @ObservationIgnored private var browser: NWBrowser?

    static let serviceType = "_scanner._tcp"
    /// The port of the scanner protocol. See docs/protocol.md.
    static let port: NWEndpoint.Port = 9400

    init() {
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: nil), using: .tcp)
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            let names = results.compactMap { result -> String? in
                if case .service(let name, _, _, _) = result.endpoint { return name }
                return nil
            }.sorted()
            Task { @MainActor in self?.names = names }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    /// The typed host wins. Without one, the app uses the first scanner that Bonjour found.
    func endpoint(typed host: String) -> NWEndpoint? {
        let typed = host.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty {
            return .hostPort(host: NWEndpoint.Host(typed), port: Self.port)
        }
        guard let name = names.first else { return nil }
        return .service(name: name, type: Self.serviceType, domain: "local.", interface: nil)
    }
}
