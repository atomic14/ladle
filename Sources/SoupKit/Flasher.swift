import CryptoKit
import Foundation

/// A link that can also restart the board.
public protocol BoardLink: Link { func lines(dtr: Bool, rts: Bool) throws }

/// Files to put on a board, described by the manifest the firmware build writes.
public struct Firmware: Sendable {
    public struct Part: Sendable { public var name: String, offset: Int, data: Data }
    public var version: String, parts: [Part]
    private struct Manifest: Decodable {
        struct Variant: Decodable { var chip: String, parts: [Entry] }
        struct Entry: Decodable { var name: String, offset: Int, size: Int, sha256: String }
        var schema_version: Int, version: String, variants: [String: Variant]
    }
    /// `file` fetches a file named in the manifest. Everything is checked before anything is written to a board.
    public init(manifest: Data, file: (String) async throws -> Data) async throws {
        guard let m = try? JSONDecoder().decode(Manifest.self, from: manifest), m.schema_version == 1, let v = m.variants["esp32c5"], v.chip == "ESP32-C5", !v.parts.isEmpty
        else { throw SoupError.damaged("This isn’t firmware for the ESP32-C5") }
        var parts: [Part] = [], end = 0
        for p in v.parts.sorted(by: { $0.offset < $1.offset }) {
            guard !p.name.contains("/"), !p.name.hasPrefix("."), p.size > 0, p.size < 1 << 23, p.offset >= end, p.offset < 1 << 23, p.offset % 4096 == 0 else { throw SoupError.damaged("The firmware’s file list is damaged") }
            let d = try await file(p.name)
            guard d.count == p.size, SHA256.hash(data: d).map({ String(format: "%02x", $0) }).joined() == p.sha256 else { throw SoupError.damaged("\(p.name) is damaged") }
            parts.append(Part(name: p.name, offset: p.offset, data: d)); end = p.offset + p.size
        }
        version = m.version; self.parts = parts
    }
    public init(folder: URL) async throws {
        func read(_ n: String) throws -> Data {
            let sub = folder.appending(path: "esp32c5").appending(path: n)   // where the build puts them
            return try Data(contentsOf: FileManager.default.fileExists(atPath: sub.path) ? sub : folder.appending(path: n))
        }
        guard let m = try? read("manifest.json") else { throw SoupError.io("There’s no manifest.json in that folder") }
        try await self.init(manifest: m) { try read($0) }
    }
    public static let releases = URL(string: "https://github.com/atomic14/ladle-firmware/releases/latest/download/")!
    /// The newest published release.
    public static func latest() async throws -> Firmware {
        func get(_ n: String) async throws -> Data {
            let (d, r) = try await URLSession.shared.data(for: URLRequest(url: releases.appending(path: n), cachePolicy: .reloadIgnoringLocalCacheData))
            switch (r as? HTTPURLResponse)?.statusCode { case 200: return d; case 404: throw SoupError.io("No firmware has been released yet"); default: throw SoupError.io("GitHub didn’t send \(n)") }
        }
        return try await Firmware(manifest: try await get("manifest.json"), file: get)
    }
}

/// Writes firmware through the loader in the ESP32-C5's ROM, over the board's own USB port.
/// The loader can't be overwritten, so an interrupted install can always be repeated.
public final class Flasher {
    private let link: BoardLink, pause: (Double) -> Void
    private var buf: [UInt8] = []
    private static let chip: UInt32 = 23, block = 1024
    public init(link: BoardLink, pause: @escaping (Double) -> Void = { Thread.sleep(forTimeInterval: $0) }) { self.link = link; self.pause = pause }

    /// `progress` runs from 0 to 1.
    public func install(_ f: Firmware, progress: (Double) -> Void) throws {
        try enterLoader()
        let info = try command(0x14, [], reply: 20)
        guard Self.word(info, 12) == Self.chip else { throw SoupError.device("This isn’t an ESP32-C5, so nothing was written") }
        guard Self.word(info, 0) & 0b101 == 0, info[4].nonzeroBitCount % 2 == 0 else { throw SoupError.device("This board is locked to signed or encrypted firmware, so nothing was written") }
        try stopWatchdogs()
        try command(0x0D, Self.bytes(0, 0))
        let size = f.parts.map { $0.offset + $0.data.count }.max()! <= 2 << 20 ? 2 << 20 : 8 << 20
        try command(0x0B, Self.bytes(0, UInt32(size), 65536, 4096, 256, 0xFFFF))
        let total = Double(f.parts.reduce(0) { $0 + $1.data.count }); var done = 0
        for p in f.parts {
            let d = [UInt8](p.data), n = (d.count + Self.block - 1) / Self.block, megabytes = Double(d.count) / 1e6
            try command(0x02, Self.bytes(UInt32(d.count), UInt32(n), UInt32(Self.block), UInt32(p.offset), 0), timeout: max(5, 30 * megabytes))   // erases first
            for k in 0..<n {
                var b = Array(d[k * Self.block..<min(d.count, (k + 1) * Self.block)]); b += [UInt8](repeating: 0xFF, count: Self.block - b.count)
                try command(0x03, Self.bytes(UInt32(Self.block), UInt32(k), 0, 0) + b, sum: b.reduce(0xEF, ^))
                done += min(Self.block, d.count - k * Self.block); progress(Double(done) / total)
            }
            let want = Insecure.MD5.hash(data: p.data).map { String(format: "%02x", $0) }.joined()
            let got = String(decoding: try command(0x13, Self.bytes(UInt32(p.offset), UInt32(d.count), 0, 0), reply: 32, timeout: max(5, 8 * megabytes)), as: UTF8.self)
            guard got.lowercased() == want else { throw SoupError.damaged("\(p.name) didn’t arrive intact. Try again.") }
        }
        try restart()
    }

    private func enterLoader() throws {
        for _ in 0..<4 {
            try link.lines(dtr: false, rts: false); pause(0.1)
            try link.lines(dtr: true, rts: false); pause(0.1)
            try link.lines(dtr: true, rts: true); try link.lines(dtr: false, rts: true); pause(0.1)   // never both low while switching
            try link.lines(dtr: false, rts: false); pause(0.2)
            for _ in 0..<5 {
                while !(try link.receive(timeout: 0.02)).isEmpty {}
                buf = []
                if (try? command(0x08, [7, 7, 0x12, 0x20] + [UInt8](repeating: 0x55, count: 32), timeout: 0.3)) != nil {
                    pause(0.05); while !(try link.receive(timeout: 0.05)).isEmpty {}   // it answers several times
                    buf = []; return
                }
            }
        }
        throw SoupError.device("The board didn’t start its loader. Hold its BOOT button while you plug it in, then try again.")
    }
    private func restart() throws { try link.lines(dtr: false, rts: true); pause(0.2); try link.lines(dtr: false, rts: false); pause(0.2) }

    /// Over USB these keep running and would restart the board halfway.
    private func stopWatchdogs() throws {
        let base: UInt32 = 0x600B_1C00, key: UInt32 = 0x50D8_3AA1
        func write(_ o: UInt32, _ v: UInt32) throws { try command(0x09, Self.bytes(base + o, v, 0xFFFF_FFFF, 0)) }
        try write(0x18, key); try write(0, 0); try write(0x18, 0)
        try command(0x0A, Self.bytes(base + 0x1C)); let feed = value
        try write(0x20, key); try write(0x1C, feed | 1 << 18); try write(0x20, 0)
    }

    // MARK: packets
    private var value: UInt32 = 0
    private static func bytes(_ w: UInt32...) -> [UInt8] { w.flatMap { [UInt8(truncatingIfNeeded: $0), UInt8(truncatingIfNeeded: $0 >> 8), UInt8(truncatingIfNeeded: $0 >> 16), UInt8(truncatingIfNeeded: $0 >> 24)] } }
    private static func word(_ b: [UInt8], _ o: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(b[o + $1]) << (8 * $1) } }

    @discardableResult private func command(_ op: UInt8, _ data: [UInt8], sum: UInt8 = 0, reply n: Int = 0, timeout: Double = 3) throws -> [UInt8] {
        var out: [UInt8] = [0xC0]
        for b in [0, op, UInt8(data.count & 255), UInt8(data.count >> 8), sum, 0, 0, 0] + data { switch b { case 0xC0: out += [0xDB, 0xDC]; case 0xDB: out += [0xDB, 0xDD]; default: out.append(b) } }
        try link.send(out + [0xC0])
        let end = Date().addingTimeInterval(timeout)
        while let r = try packet(until: end) {
            guard r.count >= 10 + n, r[0] == 1, r[1] == op else { continue }   // an older answer
            value = Self.word(r, 4)
            guard r[8 + n] == 0 else { throw SoupError.device("The board refused a step of the install (\(op), \(r[9 + n])). Try again.") }
            return Array(r[8..<8 + n])
        }
        throw SoupError.timeout
    }
    private func packet(until end: Date) throws -> [UInt8]? {
        while true {
            if let a = buf.firstIndex(of: 0xC0) {
                if let b = buf[(a + 1)...].firstIndex(of: 0xC0) {
                    let raw = buf[(a + 1)..<b]
                    if raw.isEmpty { buf.removeFirst(b); continue }
                    buf.removeFirst(b + 1)
                    var out: [UInt8] = [], escaped = false
                    for c in raw { if escaped { out.append(c == 0xDC ? 0xC0 : 0xDB); escaped = false } else if c == 0xDB { escaped = true } else { out.append(c) } }
                    return out
                }
            } else { buf = [] }
            if Date() > end { return nil }
            buf += try link.receive(timeout: 0.05)
        }
    }
}
