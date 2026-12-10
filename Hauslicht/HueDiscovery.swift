import Foundation

@MainActor
final class HueDiscovery: NSObject, NetServiceBrowserDelegate, NetServiceDelegate {
    private let browser = NetServiceBrowser()
    private var services: [NetService] = []
    private var result: CheckedContinuation<String?, Never>?
    private var timeout: Task<Void, Never>?

    static func findBridge() async -> String? {
        let discovery = HueDiscovery()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                discovery.start(continuation)
            }
        } onCancel: {
            Task { @MainActor in discovery.finish(with: nil) }
        }
    }

    private func start(_ continuation: CheckedContinuation<String?, Never>) {
        guard !Task.isCancelled else {
            continuation.resume(returning: nil)
            return
        }
        result = continuation
        browser.delegate = self
        browser.searchForServices(ofType: "_hue._tcp.", inDomain: "local.")
        timeout = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(10))
            } catch {
                return
            }
            self?.finish(with: nil)
        }
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard result != nil else { return }
        services.append(service)
        service.delegate = self
        service.resolve(withTimeout: 5)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) {
        finish(with: nil)
    }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let host = sender.hostName?.trimmingCharacters(in: CharacterSet(charactersIn: ".")),
              host.lowercased().hasSuffix(".local") else { return }
        finish(with: host)
    }

    private func finish(with host: String?) {
        guard let continuation = result else { return }
        result = nil
        timeout?.cancel()
        timeout = nil
        browser.stop()
        for service in services {
            service.stop()
        }
        services.removeAll()
        continuation.resume(returning: host)
    }
}
