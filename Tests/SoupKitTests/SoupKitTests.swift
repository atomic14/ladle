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
