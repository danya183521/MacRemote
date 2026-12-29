import Combine
import Foundation
import Network

/// Постоянный поиск приёмников Mac Remote через Bonjour.
final class MacBrowser: ObservableObject {
    @Published private(set) var macs = [DiscoveredMac]()
    /// Доступ к локальной сети запрещён в настройках системы.
    @Published private(set) var denied = false
    var onChange: ([DiscoveredMac]) -> Void = { _ in }
    private var browser: NWBrowser?
    private var running = false

    func start() {
        running = true
        browser?.cancel()
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Wire.serviceType, domain: nil), using: LocalNetwork.parameters())
        self.browser = browser
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            guard let self, let browser, self.browser === browser else { return }
            switch state {
            case .ready:
                self.denied = false
            case .waiting(let error):
                if case .dns(let code) = error, code == kDNSServiceErr_PolicyDenied { self.denied = true }
            case .failed:
                self.publish([])
                self.browser = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                    guard let self, self.running, self.browser == nil else { return }
                    self.start()
                }
            default:
                break
            }
        }
        browser.browseResultsChangedHandler = { [weak self, weak browser] results, _ in
            guard let self, let browser, self.browser === browser else { return }
            self.publish(results.compactMap { result in
                guard case .service(let name, _, _, _) = result.endpoint else { return nil }
                var print: String?
                if case .bonjour(let record) = result.metadata { print = record[Wire.fingerprintKey] }
                return DiscoveredMac(id: name, fingerprint: print, endpoint: result.endpoint)
            }.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending })
        }
        browser.start(queue: .main)
    }

    func stop() {
        running = false
        browser?.cancel()
        browser = nil
        publish([])
    }

    private func publish(_ found: [DiscoveredMac]) {
        guard found != macs else { return }
        macs = found
        onChange(found)
    }
}
