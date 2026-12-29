import Foundation
import SoupKit
// Checks every mode against a real board. usage: soupctl [seconds per test]
setvbuf(stdout, nil, _IONBF, 0)
let words = Array(CommandLine.arguments.dropFirst())
if words.first == "flash" {   // soupctl flash <build folder | latest> [port]
    guard words.count >= 2, let path = words.count > 2 ? words[2] : SerialPort.boards().first else { print("usage: soupctl flash <build folder | latest> [port]"); exit(1) }
    do {
        let f = words[1] == "latest" ? try await Firmware.latest() : try await Firmware(folder: URL(filePath: words[1])), port = try SerialPort(path: path), t0 = Date(); var last = -1
        print("Installing \(f.version) on \(path)")
        try Flasher(link: port).install(f) { let c = Int($0 * 10); if c != last { last = c; print("\(c * 10)%", terminator: " ") } }
        port.close(); print(String(format: "\nDone and checked in %.1f s", Date().timeIntervalSince(t0))); exit(0)
    } catch { print("\nFAILED:", error.localizedDescription); exit(1) }
}
let secs = CommandLine.arguments.dropFirst().first.flatMap(Double.init) ?? 5
func t() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
func pad(_ s: String) -> String { s.padding(toLength: 30, withPad: " ", startingAt: 0) }
do {
    guard let path = SerialPort.boards().first else { print("No board found"); exit(1) }
    let r = try Radio(link: try SerialPort(path: path)); defer { r.close() }
    print(path, "|", r.identity, "|", r.firmware, "|", r.limits.map { "gain \($0.gain) bandwidth \($0.bandwidth ?? [])" } ?? "")
    for (n, bits) in [(4096, 8), (4096, 10), (16380, 8)] {
        let s = Spectrum(size: 1024), t0 = t(); var c = 0, last = t0, gap = 0.0, before = r.retries, peak = Float(-200)
        while t() - t0 < secs { peak = s.db(try r.capture(Tuning(mhz: 2437), samples: n, rate: 80_000_000, bits: bits)).max()!; c += 1; gap = max(gap, t() - last); last = t() }
        before = r.retries - before
        print(pad("Snapshots \(n) x \(bits) bit"), String(format: "%.1f/s, %d retries, worst gap %.0f ms, peak %.0f dBFS", Double(c) / (t() - t0), before, gap * 1000, peak))
    }
    if r.decodesWiFi {
        try r.collectPackets(true); var tally = PacketTally(), c = 0; let t0 = t(), before = r.retries
        while t() - t0 < secs { _ = try r.capture(Tuning(mhz: 2437), samples: 4096, rate: 80_000_000); c += 1; tally.add(try r.packets(), mhz: 2437, time: t()) }
        try r.collectPackets(false)
        print(pad("Snapshots + Wi-Fi packets"), String(format: "%.1f/s, %d retries,", Double(c) / secs, r.retries - before), tally.summary.map { "\($0.packets) packets, \($0.beacons) beacons, \($0.senders) addresses" } ?? "no packets")
    }
    for (rate, nfft, navg, stride) in [(4_000_000, 256, 8, 2), (20_000_000, 256, 4, 4)] {
        let t0 = t(); var last = t0, gap = 0.0, lines = 0
        let st = try r.spectrogram(Tuning(mhz: 2437), rate: rate, nfft: nfft, navg: navg, stride: stride, tick: { _ in t() - t0 < secs }) { lines += $0.lines.count; gap = max(gap, t() - last); last = t() }
        print(pad("Spectrogram \(rate / 1_000_000) MS/s"), String(format: "%.0f lines/s, %.0f kB/s, %d bad, %d missed, worst gap %.0f ms", Double(lines) / secs, Double(st.bytes) / secs / 1000, st.crcErrors, st.missedFrames, gap * 1000))
    }
    var steps = 0; let s0 = t()
    for (a, b) in [(2130, 2730), (4790, 5990)] { try r.sweep(from: a, to: b, step: 40, gain: .auto) { _, _ in steps += 1; return true } }
    print(pad("Panorama"), "\(steps) steps in", String(format: "%.0f ms", (t() - s0) * 1000))
    var lines = 0, pic = VideoPicture(); let v0 = t()
    let vs = try r.video(Tuning(mhz: 5804, gain: .manual(60)), tick: { _ in t() - v0 < secs }) { lines += $0.lines.count; pic.add($0) }
    print(pad("TV 5806 MHz"), "\(vs.frames) blocks, \(lines) lines, \(vs.crcErrors) bad, \(vs.missedFrames) missed")
    var seen: [String: Advert] = [:], pk = 0
    for (ch, mhz) in Radio.bleChannels { let b0 = t(); _ = try r.ble(channel: ch, mhz: mhz, gain: 60, tick: { _ in t() - b0 < secs / 2 }) { pk += 1; if let a = Advert(pdu: $0.bytes) { seen[a.address] = a } } }
    print(pad("Bluetooth"), "\(pk) packets, \(seen.count) devices, \(seen.values.filter { $0.name != nil }.count) named, \(seen.values.filter { $0.maker != nil }.count) with a maker")
} catch { print("FAILED:", error.localizedDescription); exit(1) }
