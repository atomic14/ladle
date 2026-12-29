import Foundation

/// Header of one Wi-Fi packet the board decoded. The board never keeps or sends contents.
public struct WiFiPacket: Sendable, Equatable {
    public enum Kind: UInt8, Sendable { case management, control, data, other }
    public var kind: Kind, rssi: Int, intact: Bool, header: [UInt8]
    public var isBeacon: Bool { kind == .management && header.first == 0x80 }
    /// Address of the transmitter. Many control packets don't carry one.
    public var sender: [UInt8]? { (kind == .management || kind == .data) && header.count >= 16 ? Array(header[10..<16]) : nil }

    /// Splits the reply to `WPKT?`. Nil if the sizes don't add up.
    static func parse(_ d: ArraySlice<UInt8>, count: Int) -> [WiFiPacket]? {
        var out: [WiFiPacket] = [], i = d.startIndex
        while i < d.endIndex {
            let n = Int(d[i]); guard n >= 20, i + n <= d.endIndex else { return nil }
            out.append(WiFiPacket(kind: Kind(rawValue: d[i + 1]) ?? .other, rssi: Int(Int8(bitPattern: d[i + 2])), intact: d[i + 7] == 0, header: Array(d[i + 20..<i + n])))
            i += n
        }
        return out.count == count ? out : nil
    }
}

/// Totals over the last few seconds at one frequency. Addresses are only counted, never handed out.
public struct PacketTally: Sendable {
    public struct Summary: Sendable, Equatable { public var mhz: Int, packets: Int, beacons: Int, senders: Int, strongest: Int }
    public static let window = 10.0
    private var mhz = 0, seen: [(time: Double, packet: WiFiPacket)] = []
    public init() {}
    public mutating func add(_ p: [WiFiPacket], mhz m: Int, time: Double) {
        if m != mhz { mhz = m; seen = [] }
        seen += p.filter(\.intact).map { (time, $0) }
        seen.removeAll { $0.time < time - Self.window }
    }
    public var summary: Summary? {
        guard let top = seen.map(\.packet.rssi).max() else { return nil }
        return Summary(mhz: mhz, packets: seen.count, beacons: seen.count { $0.packet.isBeacon }, senders: Set(seen.compactMap(\.packet.sender)).count, strongest: top)
    }
}
