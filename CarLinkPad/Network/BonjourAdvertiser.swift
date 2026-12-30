import Foundation

/// Publishes the receiver on the local network. The ports belong to ReceiverServer; this only advertises them.
final class BonjourAdvertiser: NSObject, NetServiceDelegate {
    private var services: [NetService] = []
    private var published: Set<String> = []
    private(set) var status = "Off" { didSet { onChange?() } }
    var onChange: (() -> Void)?

    func start(_ info: ReceiverInfo) {
        stop()
        let pk = info.publicKey.map { String(format: "%02x", $0) }.joined()
        let airplay = ["deviceid": info.deviceID, "model": "CarLinkPad1,1", "srcvers": "1.0", "features": "0x0", "flags": "0x4", "pk": pk]
        let carlink = ["txtvers": "1", "id": info.deviceID, "w": "\(info.preset.width)", "h": "\(info.preset.height)", "fps": "\(info.preset.fps)",
                       "codec": "h264", "audio": "pcm", "touch": "\(TouchReport.maxContacts)", "auth": info.requiresPairing ? "1" : "0",
                       "port": "\(info.ports.control)"]
        status = "Publishing…"
        for (type, record) in [("_airplay._tcp.", airplay), ("_carlink._tcp.", carlink)] {
            let service = NetService(domain: "local.", type: type, name: info.name, port: Int32(info.ports.control))
            service.delegate = self
            service.setTXTRecord(NetService.data(fromTXTRecord: record.mapValues { Data($0.utf8) }))
            service.publish()
            services.append(service)
        }
    }

    func stop() {
        services.forEach {
            $0.delegate = nil
            $0.stop()
        }
        services = []
        published = []
        status = "Off"
    }

    func netServiceDidPublish(_ sender: NetService) {
        published.insert(sender.type)
        status = published.count == services.count ? "Broadcasting “\(sender.name)”" : "Publishing…"
    }

    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        status = "Failed (\(errorDict[NetService.errorCode]?.intValue ?? 0)) \(sender.type)"
    }
}
