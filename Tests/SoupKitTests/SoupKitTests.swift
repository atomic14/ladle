import CryptoKit
import Testing
import Foundation
@testable import SoupKit

/// Answers like the firmware. Replies arrive in small pieces to exercise reassembly.
final class FakeBoard: Link {
    var out: [UInt8] = [], corrupt = 0, sent: [String] = [], video = false
    func say(_ s: String) { out += Array((s + "\n").utf8) }
    func receive(timeout: Double) throws -> [UInt8] { let n = min(out.count, 37); defer { out.removeFirst(n) }; return Array(out[0..<n]) }
    func close() {}
    func send(_ b: [UInt8]) throws {
        for l in String(decoding: b, as: UTF8.self).split(separator: "\n") {
            let f = l.split(separator: " "); sent.append(String(l))
            switch f[0] {
            case "SYNC": say(String(l))
            case "INFO": say("C5SDR 6 burst 16380")
            case "CAPS": say("CAPS RXLIMITS FWOPT CSPEC DEMODFM GFSKPKT SWEEP WPKT")
            case "LIMITS?": say(#"LIMITS {"gain":[0,70,1],"bandwidth":[11,48,1,40],"rates":[80000000],"bits":[8,10],"extra":[[1,2]]}"#)
            case "FWOPT?": say("FWOPT 0.7.1 espsoup")
            case "CAP16":
                let n = Int(f[1])!; var p = (0..<2 * n).map { UInt8(truncatingIfNeeded: $0 % 3 == 0 ? 255 : $0) }
                say("DATA \(n) \(String(crc(p[...]), radix: 16)) 53"); if corrupt > 0 { corrupt -= 1; p.removeLast(5) }; out += p
            case "WPKT?":
                func record(_ type: UInt8, _ rssi: Int8, _ state: UInt8, _ h: [UInt8]) -> [UInt8] { [UInt8(20 + h.count), type, UInt8(bitPattern: rssi), 0, 0, 0, 1, state] + [UInt8](repeating: 0xFF, count: 12) + h }
                let from: (UInt8, UInt8) -> [UInt8] = { [$0, 0] + [UInt8](repeating: 0, count: 8) + [1, 2, 3, 4, 5, $1] + [UInt8](repeating: 0, count: 8) }
                var p = record(0, -40, 0, from(0x80, 1)) + record(2, -60, 0, from(0x08, 2)) + record(1, -30, 0, [0xD4, 0] + [UInt8](repeating: 9, count: 8)) + record(0, -10, 1, from(0x80, 3))
                say("WPKT 4 \(p.count) \(String(crc(p[...]), radix: 16)) 0"); if corrupt > 0 { corrupt -= 1; p[5] ^= 1 }; out += p
            case "CSPEC":
                say("OK CSPEC 4000000 64 8 1 8192 2")
                for s in [0, 1, 3] { let p = [UInt8](repeating: UInt8(s), count: 128); say("SPL \(s) 100 2 64 1 0 \(String(s == 1 ? 1 : crc(p[...]), radix: 16))"); out += p }
            case "STOP": if sent.contains(where: { $0.hasPrefix("CSPEC") }) { say("END CSPEC 4 4 0 0 stop") } else { say("ERR command") }
            default: say("OK")
            }
        }
    }
}

@Test func connectsAndReadsLimits() throws {
    let r = try Radio(link: FakeBoard())
    #expect(r.limits?.gain == [0, 70, 1]); #expect(r.firmware == "0.7.1 espsoup")
}
@Test func captureKeepsFFAndRecoversFromDamage() throws {
    let b = FakeBoard(), r = try Radio(link: b); b.corrupt = 1
    let iq = try r.capture(Tuning(mhz: 2437), samples: 1000, rate: 80_000_000)
    #expect(iq.count == 2000); #expect(iq[0..<4].map { Int($0 * 128) } == [-1, -1, 2, 1]); #expect(r.retries == 1)
}
@Test func settingsAreSentOnce() throws {
    let b = FakeBoard(), r = try Radio(link: b), t = Tuning(mhz: 2437)
    try r.apply(t); try r.apply(t); #expect(b.sent.filter { $0.hasPrefix("FREQ") }.count == 1)
}
@Test func continuousRunCountsDamageAndGaps() throws {
    let r = try Radio(link: FakeBoard()); var got: [UInt8] = []
    let st = try r.spectrogram(Tuning(mhz: 2437), rate: 4_000_000, nfft: 64, navg: 8, tick: { $0.frames < 2 }) { got.append($0.lines[1].first!) }
    #expect(got == [0, 3]); #expect(st == { var s = LinkStats(); s.frames = 2; s.crcErrors = 1; s.missedFrames = 1; s.bytes = 384; return s }())
}
@Test func unpacksTenBits() {
    let v = [5, 1023, 512, 511], bits = v.enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (10 * $1.offset) }
    let d = (0..<5).map { UInt8(truncatingIfNeeded: bits >> (8 * $0)) }
    let got = unpackIQ(d[...], count: 2, bits: 10).map { Int($0 * 512) }, want = [5, 1, -512, -511]
    #expect(got == want)
}
@Test func toneLandsInTheRightBin() {
    let n = 256, s = Spectrum(size: n)
    let iq = (0..<4 * n).flatMap { k -> [Float] in let a = 2 * Float.pi * 32 * Float(k) / Float(n); return [cos(a), sin(a)] }
    let d = s.db(iq), top = d.indices.max { d[$0] < d[$1] }!
    #expect(top == n / 2 + 32); #expect(abs(d[top]) < 0.1); #expect(d[n / 2 - 32] < -60)
}
@Test func parsesAdvert() {
    let data: [UInt8] = [2, 1, 6, 5, 9, 83, 111, 117, 112, 5, 0xFF, 0x4C, 0, 1, 2]
    let a = Advert(pdu: [0x40, UInt8(6 + data.count), 6, 5, 4, 3, 2, 1] + data)
    #expect(a?.address == "01:02:03:04:05:06"); #expect(a?.name == "Soup"); #expect(a?.maker == "Apple"); #expect(a?.isRandom == true)
    #expect(Advert(pdu: [0x40, 40, 1, 2, 3, 4, 5, 6]) == nil)
}
@Test func videoRowsInterlace() {
    #expect(Set((1...625).compactMap { VideoPicture.row(line: $0, ntsc: false) }) == Set(0..<576))
    #expect(Set((1...525).compactMap { VideoPicture.row(line: $0, ntsc: true) }) == Set(0..<480))
}

// MARK: channel survey
private func sweepStep(_ step: Int, busy: ClosedRange<Double>?, level: Float = 30) -> [Float] {
    (0..<128).map { k in let f = Double(step) + (Double(k) + 0.5) / 128 * 80 - 40; return busy?.contains(f) == true ? level : 0 }
}
@Test func surveyCountsBusyTime() {
    var s = ChannelSurvey()
    for i in 0..<100 { for step in stride(from: 2417, through: 2477, by: 20) { s.add(step: step, db: sweepStep(step, busy: i % 4 == 0 ? 2452...2472 : nil), time: Double(i) / 10) } }
    let r = Dictionary(uniqueKeysWithValues: s.readings(time: 10).map { ($0.number, $0) })
    #expect(r.count == 13)
    #expect(r[11]?.busy == 0.25 && r[9]?.busy == 0.25 && r[13]?.busy == 0.25)   // neighbours overlap channel 11
    #expect(r[1]?.busy == 0 && r[6]?.busy == 0)
    #expect(ChannelSurvey.quietest(Array(r.values), among: [[1], [6], [11]]).sorted() == [1, 6])
}
@Test func surveyNoticesAChannelThatIsNeverQuiet() {
    var s = ChannelSurvey()
    for i in 0..<60 { for step in stride(from: 5180, through: 5320, by: 20) { s.add(step: step, db: sweepStep(step, busy: 5190...5210), time: Double(i) / 10) } }
    let r = s.readings(time: 6)
    #expect(r.first { $0.number == 40 }?.busy == 1)
    #expect(r.first { $0.number == 52 }?.busy == 0)
}
@Test func surveyForgetsAndWaits() {
    var s = ChannelSurvey()
    for i in 0..<30 { s.add(step: 5180, db: sweepStep(5180, busy: nil), time: Double(i)) }
    #expect(s.readings(time: 30).isEmpty)      // too few listens to say anything
    for i in 0..<50 { s.add(step: 5180, db: sweepStep(5180, busy: nil), time: 100 + Double(i) / 10) }
    #expect(s.readings(time: 105).first?.looks == 50)   // the old ones are gone
}
@Test func networkSpans() {
    func span(_ c: Int, _ w: Int, _ up: Bool? = nil) -> [Int]? { ChannelSurvey.span(channel: c, width: w, above: up).map { [$0.lo, $0.hi] } }
    #expect(span(6, 20) == [2427, 2447]); #expect(span(1, 40, true) == [2402, 2442]); #expect(span(11, 40, false) == [2432, 2472])
    #expect(span(48, 80) == [5170, 5250]); #expect(span(104, 160) == [5490, 5650]); #expect(span(124, 80) == [5570, 5650])
    #expect(span(44, 40) == [5210, 5250]); #expect(span(149, 80) == [5735, 5815]); #expect(span(37, 80) == nil)
}

// MARK: labels
/// A made-up spectrum: noise, plus bursts at (centre, width) that alias like the real receiver's.
private func labels(centre: Double, rate: Double = 80, looks: Int = 200, steady: [Double] = [], bursts: (Int) -> [(Double, Double)]) -> [Label] {
    var l = Labeler(), seed: UInt64 = 7; let n = 1024, lo = centre - rate / 2
    func noise() -> Float { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Float(seed >> 40) / Float(1 << 24) * 6 - 3 }
    for i in 0..<looks {
        let gain = Float(i % 5) * 4, hot = bursts(i)   // automatic gain moves everything
        l.add((0..<n).map { k in
            let f = lo + (Double(k) + 0.5) / Double(n) * rate
            let on = hot.contains { b in [0, rate, -rate].contains { abs(f + $0 - b.0) < b.1 / 2 } } || steady.contains { abs(f - $0) < 0.05 }
            return -50 + gain + noise() + (on ? 20 : 0)
        }, lo: lo, width: rate, time: Double(i) / 75)
    }
    return l.labels()
}
@Test func labelsNothingInNoise() { #expect(labels(centre: 2437) { _ in [] }.isEmpty) }
@Test func labelsWiFiAndItsAlias() {
    let seen = labels(centre: 2412) { i in i % 10 == 0 ? [(2437, 17)] : i % 10 == 5 ? [(2462, 17)] : [] }
    #expect(seen.map(\.kind) == [.wifi(11), .wifi(6)]); #expect(seen.map(\.aliased) == [true, false]); #expect(seen.map(\.lo) == [2372, 2427])
    #expect(labels(centre: 2442) { i in i % 10 == 0 ? [(2462, 17)] : [] }.map(\.aliased) == [false])   // in view, so not aliased
    #expect(labels(centre: 5620) { i in i % 10 == 0 ? [(5620, 17)] : [] }.map(\.kind) == [.wifi(124)])
}
@Test func labelsBluetooth() {
    // Hops everywhere evenly: no advertising claim, although some land on 2426.
    #expect(labels(centre: 2442, looks: 300) { i in i % 2 == 0 ? [(2403 + Double(i * 37 % 77), 1)] : [] }.map(\.kind) == [.hopping])
    #expect(labels(centre: 2442) { i in i % 20 == 0 ? [(2426, 1.5)] : [] }.map(\.kind) == [.advertising(2426)])
    #expect(labels(centre: 2300) { i in i % 5 == 0 ? [(2310, 1.5)] : [] }.map(\.kind) == [.narrow(2310)])   // nothing known lives there
    #expect(labels(centre: 5770) { i in i % 5 == 0 ? [(5770, 1.5)] : [] }.isEmpty)   // the receiver's own offset
    // 20 MHz wide: 2402 aliases to 2422 and must not hide behind 2426, or the other way round.
    let both = labels(centre: 2426, rate: 20) { i in i % 3 == 0 ? [(2402, 1.5)] : i % 3 == 1 ? [(2426, 1.5)] : [] }
    #expect(both.map(\.kind) == [.advertising(2402), .advertising(2426)]); #expect(both.map(\.aliased) == [true, false])
}
@Test func labelsSteadyLines() {
    let r = labels(centre: 2412, steady: [2400, 2419.3]) { _ in [] }
    #expect(r.map(\.kind) == [.board(2400), .steady(2419)])
    #expect(labels(centre: 2426, rate: 20) { _ in [(2423, 1)] }.isEmpty)   // never stops, but too wide for a line
}

// MARK: Wi-Fi packets
@Test func countsPacketsWithoutDamagedOnes() throws {
    let b = FakeBoard(), r = try Radio(link: b); try r.collectPackets(true)
    b.corrupt = 1; #expect(try r.packets().isEmpty); #expect(r.retries == 1)
    let p = try r.packets(); #expect(p.count == 4); #expect(p[2].sender == nil)
    var t = PacketTally(); t.add(p, mhz: 2437, time: 0); t.add(p, mhz: 2437, time: 5)
    #expect(t.summary == .init(mhz: 2437, packets: 6, beacons: 2, senders: 2, strongest: -30))   // the damaged beacon is left out
    t.add([], mhz: 2437, time: 12); #expect(t.summary?.packets == 3)
    t.add([], mhz: 2462, time: 12); #expect(t.summary == nil)
    #expect(WiFiPacket.parse([30, 0, 0][...], count: 1) == nil)
}

// MARK: traffic
@Test func sharesTrafficBetweenNetworks() {
    func mac(_ n: UInt8) -> [UInt8] { [0, 0, 0, 0, 0, n] }
    let all: [UInt8] = [255, 255, 255, 255, 255, 255]
    func beacon(_ router: UInt8, _ name: String, _ rssi: Int) -> WiFiPacket {
        .init(kind: .management, rssi: rssi, intact: true, header: [0x80, 0, 0, 0] + all + mac(router) + mac(router) + [UInt8](repeating: 0, count: 14) + [0, UInt8(name.utf8.count)] + Array(name.utf8))
    }
    func control(_ first: UInt8, _ to: [UInt8], _ from: [UInt8] = []) -> WiFiPacket { .init(kind: .control, rssi: -50, intact: true, header: [first, 0, 0, 0] + to + from) }
    var t = Traffic()
    t.add([beacon(1, "Mine", -40), beacon(2, "Theirs", -70)], channel: 6, time: 0)
    t.add([beacon(1, "Mine", -55)], channel: 7, time: 0)   // heard next door, but quieter
    #expect(t.networks == [.init(name: "Mine", channel: 6, rssi: -40), .init(name: "Theirs", channel: 6, rssi: -70)])
    // My laptop asks to send, with the width bit set in its address. After that, an acknowledgement to it is mine too.
    t.add([control(0xD4, mac(9)), control(0xB4, mac(1), [1, 0, 0, 0, 0, 9]), control(0xD4, mac(8))], channel: 6, time: 1)
    #expect(t.share(name: "Mine", channel: 6) == .init(mine: 3, others: 1, unknown: 1))
    var broken = beacon(3, "Broken", -20); broken.intact = false; t.add([broken, beacon(4, "", -30)], channel: 6, time: 2)
    #expect(t.networks.count == 2); #expect(t.share(name: "Mine", channel: 6).others == 2)   // no name to list, still counted
    t.add([], channel: 6, time: 30); #expect(t.share(name: "Mine", channel: 6).total == 0); #expect(t.networks.count == 2)
    t.add([], channel: 6, time: 200); #expect(t.networks.isEmpty)
}

// MARK: installing firmware
/// Behaves like the loader in the ROM: framed commands, a flash that must be erased first, checksums.
final class FakeLoader: BoardLink {
    var chip: UInt32 = 23, flags: UInt32 = 0, corrupt = false, flash = [UInt8](repeating: 0, count: 1 << 20), wrote = false, resets = 0
    private var out: [UInt8] = [], packet: [UInt8]?, inLoader = false, at = 0, dtr = false, rts = false
    func close() {}
    func receive(timeout: Double) throws -> [UInt8] { let n = min(out.count, 50); defer { out.removeFirst(n) }; return Array(out[0..<n]) }
    func lines(dtr d: Bool, rts r: Bool) throws { if rts && !r { inLoader = armed; resets += 1 }; if d && !r { armed = true } else if !d && !r { armed = false }; dtr = d; rts = r }
    private var armed = false
    func send(_ b: [UInt8]) throws {
        var esc = false
        for c in b {
            if c == 0xC0 { if let p = packet, !p.isEmpty { handle(p); packet = nil } else { packet = [] } }
            else if esc { packet?.append(c == 0xDC ? 0xC0 : 0xDB); esc = false } else if c == 0xDB { esc = true } else { packet?.append(c) }
        }
    }
    private func handle(_ p: [UInt8]) {
        guard inLoader else { return }
        func w(_ o: Int) -> Int { (0..<4).reduce(0) { $0 | Int(p[8 + o + $1]) << (8 * $1) } }
        func le(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        var data: [UInt8] = [], bad: UInt8 = 0
        switch p[1] {
        case 0x14: data = le(flags) + [UInt8](repeating: 0, count: 8) + le(chip) + le(0)
        case 0x02: at = w(12); wrote = true; for k in at..<at + (w(0) + 4095) / 4096 * 4096 { flash[k] = 0xFF }
        case 0x03:
            let d = p[24...]; bad = d.count == w(0) && d.reduce(0xEF, ^) == p[4] ? 0 : 7
            for (k, b) in d.enumerated() where b != 0xFF { flash[at + w(4) * 1024 + k] &= b }
            if corrupt { flash[at + 1] ^= 1; corrupt = false }
        case 0x13: data = Array(Insecure.MD5.hash(data: flash[w(0)..<w(0) + w(4)]).map { String(format: "%02x", $0) }.joined().utf8)
        default: break
        }
        var r: [UInt8] = [1, p[1], 0, 0, 0, 0, 0, 0]; r += data; r += [bad, 0, 0, 0]
        for _ in 0..<(p[1] == 8 ? 8 : 1) { out.append(0xC0); for b in r { out += b == 0xC0 ? [0xDB, 0xDC] : b == 0xDB ? [0xDB, 0xDD] : [b] }; out.append(0xC0) }
    }
}
private func build(_ parts: [(String, Int, [UInt8])], chip: String = "ESP32-C5", damage: Bool = false) async throws -> Firmware {
    let list = parts.map { p in #"{"name":"\#(p.0)","offset":\#(p.1),"size":\#(p.2.count),"sha256":"\#(SHA256.hash(data: p.2).map { String(format: "%02x", $0) }.joined())"}"# }.joined(separator: ",")
    let m = #"{"schema_version":1,"version":"9.9","variants":{"esp32c5":{"chip":"\#(chip)","parts":[\#(list)]}}}"#
    return try await Firmware(manifest: Data(m.utf8)) { n in var d = parts.first { $0.0 == n }!.2; if damage { d[0] ^= 1 }; return Data(d) }
}
@Test func installsFirmware() async throws {
    let a = (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 7) }, b = (0..<3000).map { [0xC0, 0xDB, 0xFF, 1][$0 % 4] as UInt8 }
    let f = try await build([("a.bin", 0x2000, a), ("b.bin", 0x10000, b)]), l = FakeLoader(); var seen: [Double] = []
    try Flasher(link: l, pause: { _ in }).install(f) { seen.append($0) }
    #expect(Array(l.flash[0x2000..<0x2000 + 5000]) == a && Array(l.flash[0x10000..<0x10000 + 3000]) == b)
    #expect(seen.last == 1 && seen == seen.sorted()); #expect(l.resets == 2)   // into the loader and out again
}
@Test func refusesToInstallOnTheWrongBoard() async throws {
    let f = try await build([("a.bin", 0x2000, [1, 2, 3])])
    for change in [{ (l: FakeLoader) in l.chip = 9 }, { $0.flags = 1 }, { $0.flags = 4 }] {
        let l = FakeLoader(); change(l)
        #expect(throws: SoupError.self) { try Flasher(link: l, pause: { _ in }).install(f) { _ in } }
        #expect(!l.wrote)
    }
    let l = FakeLoader(); l.corrupt = true
    #expect(throws: SoupError.damaged("a.bin didn’t arrive intact. Try again.")) { try Flasher(link: l, pause: { _ in }).install(f) { _ in } }
}
@Test func refusesDamagedFirmware() async {
    await #expect(throws: SoupError.self) { try await build([("a.bin", 0x2000, [1, 2, 3])], damage: true) }
    await #expect(throws: SoupError.self) { try await build([("a.bin", 0x2000, [1, 2, 3])], chip: "ESP32-S3") }
    await #expect(throws: SoupError.self) { try await build([("a.bin", 0x2000, [UInt8](repeating: 1, count: 9000)), ("b.bin", 0x3000, [1])]) }   // overlap
    await #expect(throws: SoupError.self) { try await build([("../a.bin", 0x2000, [1])]) }
}
