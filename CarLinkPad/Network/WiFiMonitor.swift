import Foundation
import Network

/// Reports whether Wi-Fi is up and the iPad's own IPv4 address on it. Callbacks arrive on the main queue.
final class WiFiMonitor {
    private let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    private(set) var isConnected = false
    private(set) var address: String?
    var onChange: (() -> Void)?

    func start() {
        monitor.pathUpdateHandler = { [weak self] path in
            self?.isConnected = path.status == .satisfied
            self?.address = WiFiMonitor.wifiAddress()
            self?.onChange?()
        }
        monitor.start(queue: .main)
    }

    private static func wifiAddress() -> String? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return nil }
        defer { freeifaddrs(list) }
        for entry in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let interface = entry?.pointee, let address = interface.ifa_addr,
                  address.pointee.sa_family == sa_family_t(AF_INET), String(cString: interface.ifa_name) == "en0" else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                return String(cString: host)
            }
        }
        return nil
    }
}
