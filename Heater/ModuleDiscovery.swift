import Foundation
import Combine

// Bonjour is only a way to suggest an address. The setup flow still verifies
// /api/info and asks the user to confirm the selected module.
final class ModuleDiscovery: NSObject, ObservableObject, NetServiceBrowserDelegate, NetServiceDelegate {
    struct Candidate: Identifiable {
        let id: String
        let name: String
        let host: String
    }
    @Published private(set) var candidates: [Candidate] = []
    @Published private(set) var searching = false
    @Published private(set) var message: String?
    private var timeout: DispatchWorkItem?
    private let browser = NetServiceBrowser()
    private var services: [String: NetService] = [:]

    func start() {
        stop()
        candidates = []
        message = nil
        searching = true
        browser.delegate = self
        browser.searchForServices(ofType: "_dieselpilot._tcp.", inDomain: "local.")
        let task = DispatchWorkItem { [weak self] in
            guard let self, self.searching else { return }
            self.stop()
            if self.candidates.isEmpty {
                self.message = "Модули не найдены. Проверьте доступ к локальной сети или укажите адрес вручную."
            }
        }
        timeout = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: task)
    }
    func stop() {
        timeout?.cancel()
        timeout = nil
        browser.stop()
        services.values.forEach { $0.stop() }
        services.removeAll()
        searching = false
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard searching else { return }
        services[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 5)
    }
    func netServiceDidResolveAddress(_ sender: NetService) {
        guard searching, services[sender.name] === sender, let raw = sender.hostName else { return }
        let host = raw.hasSuffix(".") ? String(raw.dropLast()) : raw
        guard DieselPilotAPI.allowedHost(host) else { return }
        let candidate = Candidate(id: sender.name, name: sender.name, host: host)
        candidates.removeAll { $0.id == candidate.id }
        candidates.append(candidate)
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        services.removeValue(forKey: service.name)?.stop()
        candidates.removeAll { $0.id == service.name }
    }
    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        stop()
        message = "Не удалось выполнить поиск. Проверьте доступ к локальной сети или укажите адрес вручную."
    }
}
