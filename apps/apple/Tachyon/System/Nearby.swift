import Foundation

/// Finds other devices, and lets them find this one, with the system's own Bonjour service. An
/// iPhone allows no other way. The core decides what is announced.
final class Nearby: NSObject, NetServiceDelegate, NetServiceBrowserDelegate {
    var onSeen: (_ key: String, _ at: String, _ text: [String: String]) -> Void = { _, _, _ in }
    var onGone: (_ key: String) -> Void = { _ in }
    var onBlocked: () -> Void = {}

    private var mine: NetService?
    private var browser: NetServiceBrowser?
    private var others: [String: NetService] = [:]
    private var places: [String: String] = [:]

    func announce(_ card: Event) {
        if mine?.name != card.instance || mine?.port != card.port {
            mine?.stop()
            mine = NetService(domain: "local.", type: card.service, name: card.instance, port: Int32(card.port))
            mine?.delegate = self
            mine?.setTXTRecord(Self.pack(card.record))
            mine?.publish()
        } else { mine?.setTXTRecord(Self.pack(card.record)) }
        if browser == nil {
            let browser = NetServiceBrowser()
            browser.delegate = self
            browser.searchForServices(ofType: card.service, inDomain: "local.")
            self.browser = browser
        }
    }

    func stop() {
        mine?.stop()
        mine = nil
        browser?.stop()
        browser = nil
        for other in others.values { other.stopMonitoring(); other.stop() }
        others = [:]
        places = [:]
    }

    private static func pack(_ text: [String: String]) -> Data { NetService.data(fromTXTRecord: text.mapValues { Data($0.utf8) }) }

    private func report(_ service: NetService, _ record: Data?) {
        guard others[service.name] === service, let at = places[service.name], let record = record ?? service.txtRecordData() else { return }
        let text = NetService.dictionary(fromTXTRecord: record).mapValues { String(decoding: $0, as: UTF8.self) }
        onSeen(service.name, at, text)
    }

    /// The first ordinary IPv4 address.
    private static func place(_ service: NetService) -> String? {
        var spare: String?
        for data in service.addresses ?? [] {
            let ip: String? = data.withUnsafeBytes { raw in
                guard let base = raw.baseAddress, raw.count >= MemoryLayout<sockaddr_in>.size,
                      base.assumingMemoryBound(to: sockaddr.self).pointee.sa_family == sa_family_t(AF_INET) else { return nil }
                var address = base.assumingMemoryBound(to: sockaddr_in.self).pointee.sin_addr
                var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                return inet_ntop(AF_INET, &address, &text, socklen_t(INET_ADDRSTRLEN)) == nil ? nil : String(cString: text)
            }
            guard let ip else { continue }
            if !ip.hasPrefix("169.254.") { return "\(ip):\(service.port)" }
            spare = "\(ip):\(service.port)"
        }
        return spare
    }

    // MARK: what Bonjour says. All of it arrives on the main thread.

    func netServiceBrowser(_ browser: NetServiceBrowser, didFind service: NetService, moreComing: Bool) {
        guard service.name != mine?.name else { return }
        others[service.name]?.stop()
        others[service.name] = service
        service.delegate = self
        service.resolve(withTimeout: 10)
        service.startMonitoring()
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didRemove service: NetService, moreComing: Bool) {
        others[service.name]?.stopMonitoring()
        others[service.name]?.stop()
        others[service.name] = nil
        places[service.name] = nil
        onGone(service.name)
    }

    func netServiceBrowser(_ browser: NetServiceBrowser, didNotSearch errorDict: [String: NSNumber]) { onBlocked() }
    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) { onBlocked() }

    func netServiceDidResolveAddress(_ sender: NetService) {
        guard let place = Self.place(sender) else { return }
        places[sender.name] = place
        report(sender, nil)
    }

    func netService(_ sender: NetService, didUpdateTXTRecord data: Data) { report(sender, data) }

    func netService(_ sender: NetService, didNotResolve errorDict: [String: NSNumber]) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.others[sender.name] === sender, self.places[sender.name] == nil else { return }
            sender.resolve(withTimeout: 10)
        }
    }
}
