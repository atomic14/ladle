import Foundation

public struct Advert: Equatable, Sendable {
    public var address: String, isRandom: Bool, kind: String, name: String?, company: Int?, services: [Int]
    /// Parses a de-whitened advertising PDU: 2-byte header, 6-byte address (least significant first), then data records.
    public init?(pdu p: [UInt8]) {
        guard p.count >= 8 else { return nil }
        let kinds = [0: "Connectable", 2: "Broadcast", 4: "Scan reply", 6: "Scannable"], len = Int(p[1])
        guard let k = kinds[Int(p[0] & 15)], len >= 6, p.count >= 2 + len else { return nil }
        kind = k; isRandom = p[0] & 0x40 != 0
        address = p[2..<8].reversed().map { String(format: "%02X", $0) }.joined(separator: ":")
        name = nil; company = nil; services = []
        var i = 8; let end = 2 + len
        while i < end {
            let n = Int(p[i]); if n == 0 || i + 1 + n > end { break }
            let v = p[(i + 2)..<(i + 1 + n)], b = v.startIndex
            switch p[i + 1] {
            case 8, 9: if !v.isEmpty { name = String(decoding: v, as: UTF8.self) }
            case 0xFF where v.count >= 2: company = Int(v[b]) | Int(v[b + 1]) << 8
            case 2, 3: services += stride(from: 0, to: v.count - 1, by: 2).map { Int(v[b + $0]) | Int(v[b + $0 + 1]) << 8 }
            case 0x16 where v.count >= 2: services.append(Int(v[b]) | Int(v[b + 1]) << 8)
            default: break
            }
            i += 1 + n
        }
    }
    public var maker: String? {
        let companies = [0x004C: "Apple", 0x0006: "Microsoft", 0x0075: "Samsung", 0x00E0: "Google", 0x0059: "Nordic", 0x02E5: "Espressif", 0x0087: "Garmin", 0x009E: "Bose"]
        let uuids = [0xFEED: "Tile", 0xFE2C: "Google", 0xFD5A: "Samsung", 0xFCD2: "BTHome", 0xFFFA: "Drone Remote ID"]
        return company.flatMap { companies[$0] } ?? services.lazy.compactMap { uuids[$0] }.first ?? company.map { String(format: "Company 0x%04X", $0) }
    }
}
