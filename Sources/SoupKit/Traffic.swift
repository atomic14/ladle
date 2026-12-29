import Foundation

/// Whose Wi-Fi packets the board decodes on a channel: one chosen network, everyone else together, or can't tell.
/// It reads headers only, and addresses never leave it.
public struct Traffic: Sendable {
    public struct Network: Sendable, Hashable, Identifiable {
        public var name: String, channel: Int, rssi: Int
        public var id: String { "\(channel)|\(name)" }
    }
    public struct Share: Sendable, Equatable {
        public var mine = 0, others = 0, unknown = 0
        public init(mine: Int = 0, others: Int = 0, unknown: Int = 0) { self.mine = mine; self.others = others; self.unknown = unknown }
        public var total: Int { mine + others + unknown }
    }
    public static let window = 20.0, memory = 120.0
    private struct Router { var name: String, heard: [Int: (sum: Int, count: Int)] = [:], last = 0.0
        /// 2.4 GHz channels overlap, so a router is heard next door too. It is loudest at home.
        var home: (channel: Int, rssi: Int) { heard.map { ($0.key, $0.value.sum / $0.value.count) }.max { ($0.1, -$0.0) < ($1.1, -$1.0) }.map { (channel: $0.0, rssi: $0.1) }! }
    }
    private struct Seen { var time: Double, channel: Int, to: UInt64, from: UInt64?, third: UInt64? }
    private var routers: [UInt64: Router] = [:], clients: [UInt64: (router: UInt64, time: Double)] = [:], seen: [Seen] = []
    public init() {}

    private static func address(_ h: [UInt8], _ o: Int) -> UInt64? { h.count >= o + 6 ? h[o..<o + 6].reduce(0) { $0 << 8 | UInt64($1) } : nil }
    private static let group: UInt64 = 1 << 40

    public mutating func add(_ packets: [WiFiPacket], channel: Int, time: Double) {
        for p in packets where p.intact {
            guard let to = Self.address(p.header, 4) else { continue }
            let full = p.kind == .management || p.kind == .data
            // Control packets may set the group bit in the sender's address to signal their width.
            let from = Self.address(p.header, 10).map { p.kind == .control ? $0 & ~Self.group : $0 }, third = full ? Self.address(p.header, 16) : nil
            if p.header[0] == 0x80 || p.header[0] == 0x50, p.kind == .management, let b = third, p.header.count >= 38, p.header.count >= 38 + Int(p.header[37]) {
                let raw = p.header[38..<38 + Int(p.header[37])], name = raw.allSatisfy { $0 == 0 } ? "" : String(decoding: raw, as: UTF8.self)
                var r = routers[b] ?? Router(name: name)
                if !name.isEmpty { r.name = name }   // hidden networks give their name only in replies
                let old = r.heard[channel] ?? (0, 0); r.heard[channel] = (old.sum + p.rssi, old.count + 1); r.last = time; routers[b] = r
            }
            // Data, and control packets that name both ends, show which router a device talks to.
            if p.kind != .management, let from {
                for (a, b) in [(to, from), (from, to)] where routers[a] != nil && routers[b] == nil && b & Self.group == 0 { clients[b] = (a, time) }
            }
            seen.append(Seen(time: time, channel: channel, to: to, from: from, third: third))
        }
        seen.removeAll { $0.time < time - Self.window }
        routers = routers.filter { $0.value.last > time - Self.memory }; clients = clients.filter { $0.value.time > time - Self.memory }
    }
    /// Networks that announce a name, strongest first.
    public var networks: [Network] {
        var best: [String: Network] = [:]
        for r in routers.values where !r.name.isEmpty {
            let h = r.home, n = Network(name: r.name, channel: h.channel, rssi: h.rssi)
            if (best[n.id]?.rssi ?? -999) < n.rssi { best[n.id] = n }
        }
        return best.values.sorted { ($0.rssi, $1.id) > ($1.rssi, $0.id) }
    }
    /// Packets decoded on a channel in the last `window` seconds of listening.
    public func share(name: String, channel: Int) -> Share {
        var out = Share()
        for s in seen where s.channel == channel {
            let ends = [s.from, s.third, s.to].compactMap { $0 }
            guard let b = ends.first(where: { routers[$0] != nil }) ?? ends.compactMap({ clients[$0]?.router }).first, let r = routers[b] else { out.unknown += 1; continue }
            if r.name == name { out.mine += 1 } else { out.others += 1 }
        }
        return out
    }
}
