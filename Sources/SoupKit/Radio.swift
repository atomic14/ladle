import Foundation
import zlib

public func crc(_ b: ArraySlice<UInt8>) -> UInt32 {
    b.withUnsafeBytes { UInt32(truncatingIfNeeded: crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt(b.count))) }
}

public enum Gain: Equatable, Hashable, Sendable { case auto, manual(Int) }

public struct Tuning: Equatable, Sendable {
    public var mhz: Int, gain: Gain, bandwidth: Int   // bandwidth 0 = widest
    public init(mhz: Int, gain: Gain = .auto, bandwidth: Int = 0) { self.mhz = mhz; self.gain = gain; self.bandwidth = bandwidth }
}

public struct Limits: Decodable, Equatable, Sendable {
    public var gain: [Int], bandwidth: [Int]?, rates: [Int], bits: [Int]
}

public struct LinkStats: Sendable, Equatable { public var frames = 0, crcErrors = 0, missedFrames = 0, bytes = 0; public init() {} }

/// Client for the ESP-SDR burst protocol 6 and the ESPsoup C5 extensions.
/// Written from docs/espsoup-c5.md, docs/rx-controls.md and README.md of the firmware. Blocking; use from one thread.
public final class Radio {
    public static let rates = [80_000_000, 40_000_000, 20_000_000, 10_000_000, 8_000_000, 4_000_000]
    public private(set) var identity = "", firmware = "", caps = Set<String>(), limits: Limits?
    public private(set) var retries = 0
    private let link: Link
    private var buf: [UInt8] = [], head = 0
    private var mhz: Int?, gain: Gain?, bandwidth: Int?

    public init(link: Link) throws {
        self.link = link
        try sync()
        identity = try ask("INFO")
        guard identity.contains("SDR 6 burst") else { throw SoupError.device("Unexpected firmware: \(identity.prefix(60))") }
        caps = Set(try ask("CAPS").split(separator: " ").dropFirst().map(String.init))
        if caps.contains("RXLIMITS") { limits = try? JSONDecoder().decode(Limits.self, from: Data(try ask("LIMITS?").dropFirst(7).utf8)) }
        if caps.contains("FWOPT") { firmware = String(try ask("FWOPT?").dropFirst(6)) }
    }
    public func close() {
        try? write("STOP")
        if caps.contains("SERIALLEASE") || caps.contains("DUALSERIAL") { try? sync(); _ = try? ask("RELEASE", timeout: 0.5) }
        link.close()
    }
    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    // MARK: bytes and lines
    private var queued: Int { buf.count - head }
    private func fill(_ timeout: Double) throws {
        let d = try link.receive(timeout: timeout)
        if d.isEmpty { return }
        if head > 1 << 18 || head == buf.count { buf.removeFirst(head); head = 0 }
        buf += d
    }
    private func take(_ n: Int, timeout: Double = 5, idle: Double = 0.6) throws -> ArraySlice<UInt8> {
        var last = Self.now(); let end = last + timeout
        while queued < n {
            let before = queued; try fill(0.05); let t = Self.now()
            if queued > before { last = t } else if t - last > idle || t > end { throw SoupError.timeout }
        }
        defer { head += n }
        return buf[head..<head + n]
    }
    private func line(timeout: Double = 5) throws -> String {
        let end = Self.now() + timeout; var from = head
        while true {
            if let i = buf[from...].firstIndex(of: 10) {
                guard i - head <= 4096 else { throw SoupError.damaged("Invalid header") }
                let s = String(decoding: buf[head..<i], as: UTF8.self); head = i + 1
                return s.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if queued > 4096 { throw SoupError.damaged("Invalid header") }
            let scanned = queued; try fill(0.05); from = head + scanned
            if Self.now() > end { throw SoupError.timeout }
        }
    }
    public func write(_ s: String) throws { try link.send(Array((s + "\n").utf8)) }
    @discardableResult public func ask(_ s: String, timeout: Double = 5) throws -> String { try write(s); return try line(timeout: timeout) }
    private func ok(_ s: String) throws { let r = try ask(s); guard r.hasPrefix("OK") else { throw SoupError.device("\(s): \(r)") } }
    public func need(_ cap: String) throws { guard caps.contains(cap) else { throw SoupError.unsupported(cap) } }

    /// Stops whatever is running and drops everything before a fresh echoed marker.
    public func sync() throws {
        for _ in 0..<5 {
            try write("STOP"); let marker = "SYNC \(UInt64.random(in: 1...UInt64(Int64.max)))"; try write("\n" + marker)
            let want = Array((marker + "\n").utf8), end = Self.now() + 1.5
            while Self.now() < end {
                try fill(0.05)
                if let r = buf[head...].firstRange(of: want) { head = r.upperBound; return }
                if queued > want.count { head = buf.count - want.count }
            }
        }
        throw SoupError.device("No answer from the board. It needs ESP-SDR or ESPsoup firmware; if it has it, unplug and replug it.")
    }

    // MARK: settings
    public func apply(_ t: Tuning) throws {
        // Gain first: after TV mode, automatic gain stays about 25 dB low until the next FREQ.
        try applyGain(t.gain)
        if mhz != t.mhz { mhz = nil; try ok("FREQ \(t.mhz)"); mhz = t.mhz }
        if limits?.bandwidth != nil, bandwidth != t.bandwidth { bandwidth = nil; try ok("BANDWIDTH \(t.bandwidth)"); bandwidth = t.bandwidth }
    }
    private func applyGain(_ g: Gain) throws {
        guard gain != g else { return }
        gain = nil
        switch g { case .auto: try ok("GAIN HARDWARE"); case .manual(let n): try ok("GAIN MANUAL \(n)") }
        gain = g
    }
    private func rateIndex(_ hz: Int) throws -> Int {
        guard let i = Self.rates.firstIndex(of: hz) else { throw SoupError.unsupported("\(hz) samples/s") }; return i
    }

    // MARK: snapshots
    /// Interleaved I, Q in -1...1. Q is negated, as the protocol asks of hosts. Damaged snapshots are repeated.
    public func capture(_ t: Tuning, samples n: Int, rate: Int, bits: Int = 8) throws -> [Float] {
        try apply(t); let r = try rateIndex(rate)
        for attempt in 0..<4 {
            do {
                let h = try ask("CAP\(bits * 2) \(n) \(r)").split(separator: " ")
                if h.first == "ERR" { throw SoupError.device(h.joined(separator: " ")) }
                guard h.count == 4, h[0] == "DATA", Int(h[1]) == n, let sum = UInt32(h[2], radix: 16) else { throw SoupError.damaged("Invalid data header") }
                let d = try take((n * bits * 2 + 7) / 8)
                guard crc(d) == sum else { throw SoupError.damaged("Checksum error") }
                return unpackIQ(d, count: n, bits: bits)
            } catch let e as SoupError {
                switch e { case .timeout, .damaged: retries += 1; try sync(); if attempt == 3 { throw e }
                default: throw e }
            }
        }
        throw SoupError.timeout
    }

    // MARK: Wi-Fi packets
    public var decodesWiFi: Bool { caps.contains("WPKT") }
    /// Collecting takes memory that the continuous modes want, so switch it off before those.
    public func collectPackets(_ on: Bool) throws { try need("WPKT"); try ok(on ? "WPKT ON" : "WPKT OFF") }
    /// Packets since the last call. A damaged reply is counted in `retries` and dropped.
    public func packets() throws -> [WiFiPacket] {
        do {
            let h = try ask("WPKT?").split(separator: " ")
            if h.first == "ERR" { throw SoupError.device(h.joined(separator: " ")) }
            guard h.count == 5, h[0] == "WPKT", let n = Int(h[1]), let size = Int(h[2]), (0...4096).contains(size), let sum = UInt32(h[3], radix: 16) else { throw SoupError.damaged("Invalid packet header") }
            let d = try take(size)
            guard crc(d) == sum, let p = WiFiPacket.parse(d, count: n) else { throw SoupError.damaged("Checksum error") }
            return p
        } catch let e as SoupError {
            switch e { case .timeout, .damaged: retries += 1; try sync(); return []
            default: throw e }
        }
    }

    // MARK: sweep
    /// Device-side panorama. Bins are dB (arbitrary reference), -rate/2...+rate/2 around each step.
    public func sweep(from: Int, to: Int, step: Int, rate: Int = 80_000_000, nfft: Int = 128, navg: Int = 8, gain: Gain, onStep: (Int, [Float]) -> Bool) throws {
        try need("SWEEP"); try applyGain(gain); mhz = nil
        try write("SWEEP \(from) \(to) \(step) \(try rateIndex(rate)) \(nfft) \(navg)")
        var stopping = false
        do {
            while true {
                let f = try line().split(separator: " ")
                if f.first == "END" { return }
                if f.first == "ERR" { throw SoupError.device(f.joined(separator: " ")) }
                guard f.count >= 4, f[0] == "SWP", let m = Int(f[1]), let n = Int(f[2]), (1...4096).contains(n), let sum = UInt32(f[3], radix: 16) else { throw SoupError.damaged("Invalid sweep header") }
                let d = try take(n * 2)
                guard crc(d) == sum else { throw SoupError.damaged("Checksum error") }
                let b = d.startIndex
                let bins = (0..<n).map { Float(Int16(bitPattern: UInt16(d[b + 2 * $0]) | UInt16(d[b + 2 * $0 + 1]) << 8)) / 100 }
                if !onStep(m, bins) && !stopping { stopping = true; try write("STOP") }
            }
        } catch SoupError.damaged(let s) { try sync(); throw SoupError.damaged(s) } catch SoupError.timeout { try sync(); throw SoupError.timeout }
    }

    // MARK: continuous runs
    /// `size` gives the payload length for a header, or nil when it is not a frame. `tick` runs at least every 100 ms; return false to stop.
    private func run(_ cmd: String, tag: String, crcAt: Int, size: ([Substring]) -> Int?, tick: (LinkStats) -> Bool, deliver: ([Substring], ArraySlice<UInt8>) -> Void) throws -> LinkStats {
        let r = try ask(cmd)
        guard r.hasPrefix("OK \(tag)") else { throw SoupError.device("\(tag): \(r)") }
        var st = LinkStats(), last = -1, stopAt: Double?
        do {
            while true {
                if stopAt == nil, !tick(st) { try write("STOP"); stopAt = Self.now() }
                if queued == 0 {
                    try fill(0.1)
                    if queued == 0 { if let s = stopAt, Self.now() - s > 3 { throw SoupError.timeout }; continue }
                }
                let f = try line().split(separator: " ")
                if f.count > 1, f[0] == "END", f[1] == tag { return st }
                guard let n = size(f), n >= 0, n < 1 << 20, f.count > crcAt, let sum = UInt32(f[crcAt], radix: 16), let seq = Int(f[1]) else { throw SoupError.damaged("Invalid \(tag) header") }
                let d = try take(n); st.bytes += n
                if last >= 0, seq > last + 1 { st.missedFrames += seq - last - 1 }
                last = seq
                guard crc(d) == sum else { st.crcErrors += 1; continue }
                st.frames += 1; deliver(f, d)
            }
        } catch let e as SoupError { if e != .disconnected { try? sync() }; throw e }
    }

    public struct SpectrumBlock { public var micros: Int, gap: Int, nfft: Int, lines: [ArraySlice<UInt8>] }
    /// Near gap-free spectrogram. Codes are 0.5 dB steps, -rate/2...+rate/2.
    /// The board accepts powers of two with nfft * navg * stride <= 4096.
    public func spectrogram(_ t: Tuning, rate: Int, nfft: Int, navg: Int, stride: Int = 1, tick: (LinkStats) -> Bool, onBlock: (SpectrumBlock) -> Void) throws -> LinkStats {
        try need("CSPEC"); try apply(t)
        return try run("CSPEC \(try rateIndex(rate)) \(nfft) \(navg) 1 \(stride)", tag: "CSPEC", crcAt: 7,
            size: { f in f.count >= 8 && f[0] == "SPL" ? (Int(f[3]) ?? -1) * (Int(f[4]) ?? 0) : nil }, tick: tick) { f, d in
            let w = Int(f[4])!, s = d.startIndex
            onBlock(SpectrumBlock(micros: Int(f[2]) ?? 0, gap: Int(f[6]) ?? 0, nfft: w, lines: (0..<Int(f[3])!).map { d[(s + $0 * w)..<(s + ($0 + 1) * w)] }))
        }
    }

    public struct VideoBlock { public var width: Int, locked: Bool, verticalLock: Bool, ntsc: Bool, lines: [VideoLine] }
    public struct VideoLine { public var number: Int, flags: UInt8, pixels: ArraySlice<UInt8> }
    public enum Standard: Int, CaseIterable, Sendable { case auto = 0, pal, ntsc }
    /// Analog video demodulated on the board. Needs a manual gain.
    public func video(_ t: Tuning, width: Int = 48, standard: Standard = .auto, kBps: Int = 800, tick: (LinkStats) -> Bool, onBlock: (VideoBlock) -> Void) throws -> LinkStats {
        try need("DEMODFM"); try apply(t)
        return try run("VFM 2 2 \(width) \(standard.rawValue) 0 1 \(kBps)", tag: "VFM", crcAt: 6,
            size: { f in f.count >= 10 && f[0] == "VFL" ? (Int(f[3]) ?? -1) * (8 + (Int(f[4]) ?? 0)) : nil }, tick: tick) { f, d in
            let px = Int(f[4])!, st = Int(f[9]) ?? 0, s = d.startIndex
            onBlock(VideoBlock(width: px, locked: st & 1 != 0, verticalLock: st & 2 != 0, ntsc: st & 4 != 0, lines: (0..<Int(f[3])!).map { k in
                let o = s + k * (8 + px)
                return VideoLine(number: Int(d[o]) | Int(d[o + 1]) << 8, flags: d[o + 2], pixels: d[(o + 8)..<(o + 8 + px)])
            }))
        }
    }

    public struct Packet { public var channel: Int, rssi: Double, bytes: [UInt8] }
    public static let bleChannels = [(37, 2402), (38, 2426), (39, 2480)]
    /// CRC-valid BLE advertising packets on one channel. Needs a manual gain: the hardware AGC changes inside packets.
    public func ble(channel: Int, mhz: Int, gain: Int, tick: (LinkStats) -> Bool, onPacket: (Packet) -> Void) throws -> LinkStats {
        try need("GFSKPKT"); try apply(Tuning(mhz: mhz, gain: .manual(gain)))
        return try run("GFSK 4 2 1000 0 37 8e89bed6 32 1 \(channel) 1", tag: "GFSK", crcAt: 9,
            size: { f in f.count >= 10 && f[0] == "GPK" ? Int(f[3]) : nil }, tick: tick) { f, d in
            onPacket(Packet(channel: channel, rssi: (Double(f[5]) ?? 0) / 10, bytes: Array(d)))
        }
    }
}

/// 8 bit: signed bytes I, Q. 10 bit: I in bits 0-9 and Q in bits 10-19 of a little-endian bit stream.
public func unpackIQ(_ d: ArraySlice<UInt8>, count n: Int, bits: Int) -> [Float] {
    var out = [Float](repeating: 0, count: 2 * n); let s = d.startIndex
    if bits == 8 {
        for k in 0..<n { out[2 * k] = Float(Int8(bitPattern: d[s + 2 * k])) / 128; out[2 * k + 1] = -Float(Int8(bitPattern: d[s + 2 * k + 1])) / 128 }
        return out
    }
    func field(_ i: Int) -> Float {
        let bit = i * 10, o = s + bit >> 3
        let w = Int(d[o]) | Int(d[o + 1]) << 8
        let v = (w >> (bit & 7)) & 1023
        return Float(v > 511 ? v - 1024 : v) / 512
    }
    for k in 0..<n { out[2 * k] = field(2 * k); out[2 * k + 1] = -field(2 * k + 1) }
    return out
}
