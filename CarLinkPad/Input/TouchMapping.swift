import CoreGraphics
import Foundation

/// Maps view points to stream pixels for video drawn aspect-fit, matching AVLayerVideoGravity.resizeAspect.
struct AspectFit {
    let videoRect: CGRect
    let target: CGSize

    /// `video` is the picture's own size and `target` the negotiated touch resolution.
    init?(view: CGSize, video: CGSize, target: CGSize) {
        guard view.width > 0, view.height > 0, video.width > 0, video.height > 0, target.width > 0, target.height > 0 else { return nil }
        let scale = min(view.width / video.width, view.height / video.height)
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        videoRect = CGRect(x: (view.width - size.width) / 2, y: (view.height - size.height) / 2, width: size.width, height: size.height)
        self.target = target
    }

    func contains(_ point: CGPoint) -> Bool { return videoRect.contains(point) }

    /// Points outside the picture clamp to its edge, so a drag that leaves the video still ends at the border.
    func map(_ point: CGPoint) -> (x: UInt16, y: UInt16) {
        func scaled(_ value: CGFloat, _ origin: CGFloat, _ length: CGFloat, _ pixels: CGFloat) -> UInt16 {
            return UInt16(min(max((value - origin) / length * pixels, 0), pixels - 1))
        }
        return (scaled(point.x, videoRect.minX, videoRect.width, target.width),
                scaled(point.y, videoRect.minY, videoRect.height, target.height))
    }
}

/// Five-finger absolute digitizer report, 32 bytes:
/// report ID | active contacts | 5 x (tip switch u8, contact ID u8, x u16 LE, y u16 LE)
struct TouchReport: Equatable {
    static let maxContacts = 5
    static let reportID: UInt8 = 1

    struct Contact: Equatable {
        var id: UInt8
        var isDown: Bool
        var x: UInt16
        var y: UInt16
    }
    var contacts: [Contact]

    var encoded: Data {
        var out = Data([TouchReport.reportID, UInt8(contacts.count)])
        for contact in contacts.prefix(TouchReport.maxContacts) {
            out.append(contentsOf: [contact.isDown ? 1 : 0, contact.id, UInt8(contact.x & 0xff), UInt8(contact.x >> 8),
                                    UInt8(contact.y & 0xff), UInt8(contact.y >> 8)])
        }
        out.append(Data(count: 2 + 6 * TouchReport.maxContacts - out.count))
        return out
    }

    /// USB HID report descriptor for the layout above, sent to the peer in the SETUP reply.
    static func descriptor(width: Int, height: Int) -> Data {
        func max16(_ v: Int) -> [UInt8] { return [0x26, UInt8((v - 1) & 0xff), UInt8((v - 1) >> 8)] }
        let finger: [UInt8] = [
            0x05, 0x0D, 0x09, 0x22, 0xA1, 0x02,             // Digitizer, Finger, Collection (Logical)
            0x09, 0x42, 0x15, 0x00, 0x25, 0x01, 0x75, 0x01, 0x95, 0x01, 0x81, 0x02,   // Tip Switch, 1 bit
            0x95, 0x07, 0x81, 0x03,                         // 7 bits padding
            0x09, 0x51, 0x25, 0x7F, 0x75, 0x08, 0x95, 0x01, 0x81, 0x02,               // Contact Identifier
            0x05, 0x01, 0x75, 0x10, 0x95, 0x01, 0x09, 0x30] + max16(width) + [0x81, 0x02,   // X
            0x09, 0x31] + max16(height) + [0x81, 0x02,                                      // Y
            0xC0]
        var out: [UInt8] = [
            0x05, 0x0D, 0x09, 0x04, 0xA1, 0x01, 0x85, reportID,                       // Touch Screen, Report ID
            0x09, 0x54, 0x15, 0x00, 0x25, UInt8(maxContacts), 0x75, 0x08, 0x95, 0x01, 0x81, 0x02]   // Contact Count
        for _ in 0..<maxContacts { out += finger }
        return Data(out + [0xC0])
    }
}

/// Gives each finger a stable contact ID from touch-down to lift-off.
struct TouchTracker<Key: Hashable> {
    private var active: [Key: TouchReport.Contact] = [:]
    var isEmpty: Bool { return active.isEmpty }

    /// Returns false when all contact slots are taken.
    mutating func begin(_ key: Key, x: UInt16, y: UInt16) -> Bool {
        let used = Set(active.values.map { $0.id })
        guard let id = (0..<UInt8(TouchReport.maxContacts)).first(where: { !used.contains($0) }) else { return false }
        active[key] = TouchReport.Contact(id: id, isDown: true, x: x, y: y)
        return true
    }

    /// Returns false for touches that never began inside the video.
    mutating func move(_ key: Key, x: UInt16, y: UInt16) -> Bool {
        guard active[key] != nil else { return false }
        active[key]?.x = x
        active[key]?.y = y
        return true
    }

    /// Marks touches as lifted, returns the report that says so, then frees their slots.
    mutating func end(_ keys: [Key]) -> TouchReport? {
        let known = keys.filter { active[$0] != nil }
        guard !known.isEmpty else { return nil }
        for key in known { active[key]?.isDown = false }
        let result = report
        for key in known { active[key] = nil }
        return result
    }

    var report: TouchReport { return TouchReport(contacts: active.values.sorted { $0.id < $1.id }) }
}
