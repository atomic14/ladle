import AppKit
import SoupKit

enum Mode: String, Codable, CaseIterable, Identifiable { case spectrum = "Spectrum", panorama = "Panorama", tv = "TV", bluetooth = "Bluetooth", wifi = "Wi-Fi"; var id: String { rawValue } }

struct Settings: Codable, Equatable {
    var mode = Mode.spectrum, mhz = 2437, tvMHz = 5806, rate = 80_000_000, gapFree = false
    var autoGain = true, gain = 60, bandwidth = 0, standard = 0, running = true
    var tuning: Tuning { Tuning(mhz: mhz, gain: autoGain ? .auto : .manual(gain), bandwidth: bandwidth) }
    var rates: [Int] { gapFree ? [20_000_000, 10_000_000, 8_000_000, 4_000_000] : Radio.rates }
}

/// Data handed from the radio thread to the drawing code.
final class Scope: @unchecked Sendable {
    static let columns = 1024
    /// One line of levels in dB, covering `lo` to `lo + width`: MHz, or positions along `Band` for the panorama.
    struct Row { var db: [Float], lo: Float, width: Float }
    struct Snapshot { var trace = Row(db: [], lo: 0, width: 1), peak: [Float] = [], floor = Float.nan, generation = 0, rowsPerSecond = 0.0, received = 0
        /// Levels shown, in dB from just under the noise. Panorama levels are averages, so they vary less.
        var span: Float = 60
    }
    private let lock = NSLock()
    private var rows: [Row] = [], state = Snapshot(), average = Float.nan, target = Float.nan, times: [Double] = []
    private var _map = [Float](repeating: 0, count: Int(Band.total)), kind = ""
    var now: Snapshot { lock.withLock { state } }
    /// Strongest recent level at each MHz the board receives, 0...1.
    var map: [Float] { lock.withLock { _map } }
    /// Starts again only when the new data can't share a scale with the old.
    func begin(_ k: String) {
        lock.withLock {
            times = []; state.rowsPerSecond = 0
            guard kind != k else { return }
            kind = k; rows = []; average = .nan; target = .nan
            state = Snapshot(generation: state.generation + 1, span: k == "panorama" ? 36 : 60)
        }
    }
    func push(_ db: [Float], lo: Double, width: Double, panorama: Bool = false) {
        guard !db.isEmpty else { return }
        let n = Self.columns, d = db.count == n ? db : (0..<n).map { k -> Float in
            let x = max(0, (Float(k) + 0.5) * Float(db.count) / Float(n) - 0.5), a = min(Int(x), db.count - 1), b = min(a + 1, db.count - 1)
            return db[a] + (db[b] - db[a]) * (x - Float(a))
        }
        let sorted = stride(from: 0, to: n, by: 8).map { d[$0] }.filter { $0 > -900 }.sorted()
        guard !sorted.isEmpty else { return }
        let f = sorted[sorted.count * 6 / 10] - (panorama ? 6 : 9),   // the edges roll off, so the middle levels are the noise
             row = Row(db: d, lo: Float(lo), width: Float(width)), t = ProcessInfo.processInfo.systemUptime
        lock.withLock {
            // The scale moves only when the noise level really has, so the plot doesn't bob.
            average = average.isNaN ? f : average * 0.95 + f * 0.05
            if target.isNaN || abs(average - target) > 3 { target = average }
            state.floor = state.floor.isNaN ? target : state.floor + (target - state.floor) * 0.08
            if state.trace.db.count == n, state.trace.width == row.width {
                let shift = Int(((row.lo - state.trace.lo) / row.width * Float(n)).rounded()), old = state.trace.db, top = state.peak
                var trace = d, peak = d
                for k in 0..<n where old.indices.contains(k + shift) {
                    trace[k] = max(d[k], old[k + shift] * 0.8 + d[k] * 0.2); peak[k] = max(trace[k], top[k + shift] - 0.12)
                }
                state.trace = Row(db: trace, lo: row.lo, width: row.width); state.peak = peak
            } else { state.trace = row; state.peak = d }
            let keep: Float = panorama ? 0.95 : 0.985
            for m in 0..<Int(width) {
                guard let v = panorama ? lo + Double(m) : Band.position(lo + Double(m)), v >= 0, Int(v) < _map.count else { continue }
                let a = m * n / Int(width), b = max(a + 1, (m + 1) * n / Int(width))
                _map[Int(v)] = max(max(0, min(1, (d[a..<min(b, n)].max()! - state.floor) / state.span)), _map[Int(v)] * keep)
            }
            times.append(t); times.removeAll { $0 < t - 3 }
            if times.count > 2 { state.rowsPerSecond = Double(times.count - 1) / (t - times[0]) }
            state.received += 1; rows.append(row); if rows.count > 240 { rows.removeFirst(rows.count - 240) }
        }
    }
    /// Marks activity on the dial for modes without a plot. `level` is dB above the quiet level.
    func hear(_ mhz: Int, level: Float) {
        lock.withLock { if let v = Band.position(Double(mhz)), Int(v) < _map.count { _map[Int(v)] = max(max(0, min(1, 0.15 + level / 45)), _map[Int(v)] * 0.97) } }
    }
    func drain() -> [Row] { lock.withLock { defer { rows = [] }; return rows } }
}

struct Device: Identifiable, Equatable { var id: String { advert.address }; var advert: Advert, rssi: Double, packets: Int, seen: Date, history: [Double] = [] }

@MainActor final class Engine: ObservableObject {
    @Published var settings: Settings { didSet { if settings != oldValue { box.set(settings); UserDefaults.standard.set(try? JSONEncoder().encode(settings), forKey: slot == 0 ? "settings" : "settings2") } } }
    @Published var status = "Looking for a board…"
    @Published var connected = false
    @Published var firmware = ""
    @Published var problem: String?
    @Published var rateText = ""
    @Published var retries = 0
    @Published var worstGap = 0.0
    @Published var devices: [Device] = []
    @Published var picture: CGImage?
    @Published var videoNote = ""
    @Published var limits: Limits?
    @Published var bleMHz = 0
    @Published var channels: [ChannelSurvey.Reading] = []
    @Published var surveySeconds = 0
    /// What the signals in Spectrum look like. Each stays a few seconds after it was last seen, so tags don't flicker.
    @Published private(set) var labels: [SoupKit.Label] = []
    /// Wi-Fi packets decoded at the tuned frequency. Nil without the firmware for it, or when there were none.
    @Published var decoded: PacketTally.Summary?
    /// Whether the firmware hands over Wi-Fi packets.
    @Published var decodes = false
    @Published var heard: [Traffic.Network] = []
    @Published var share = Traffic.Share()
    /// Progress of a firmware install, 0...1. Nil when there isn't one.
    @Published var installing: Double?
    @Published var installNote: String?
    @Published var installFailed = false
    func install(_ f: Firmware) { installing = 0; installNote = "Starting the loader…"; installFailed = false; box.job = f }
    /// 0 is the board Ladle always uses, 1 the optional second one.
    let slot: Int
    /// Off means the board is let go, so other programs can use it.
    var enabled: Bool { get { box.enabled } set { if box.enabled != newValue { box.enabled = newValue } } }
    /// The network whose traffic is wanted, in Wi-Fi mode.
    var pick: (name: String, channel: Int)? { get { box.pick } set { box.pick = newValue } }
    /// Another board is decoding packets, so this one only measures.
    var helped: Bool { get { box.helped } set { box.helped = newValue } }
    private var labelled: [String: (SoupKit.Label, Double)] = [:], labelRange = (0.0, 0.0)
    func label(_ found: [SoupKit.Label], lo: Double, width: Double) {
        let t = ProcessInfo.processInfo.systemUptime
        if labelRange != (lo, width) { labelled = labelRange.1 == width ? labelled.filter { !$0.value.0.aliased } : [:]; labelRange = (lo, width) }
        // A new Wi-Fi label replaces older ones for channels that overlap it.
        for case .wifi(let n) in found.map(\.kind) {
            guard let f = found.first(where: { $0.kind == .wifi(n) })?.realMHz else { continue }
            labelled = labelled.filter { if case .wifi(let m) = $0.value.0.kind { m == n || abs($0.value.0.realMHz - f) >= 15 } else { true } }
        }
        for l in found { labelled[l.id] = (l, t) }
        labelled = labelled.filter { $0.value.1 > t - 6 }
        let list = labelled.values.map(\.0).sorted { ($0.lo, $0.id) < ($1.lo, $1.id) }
        if list != labels { labels = list }
    }
    let scope = Scope()
    private let box: Box
    private let worker: Worker

    /// Settings as the radio thread sees them; `version` tells it when to restart a run.
    final class Box: @unchecked Sendable {
        private let lock = NSLock(); private var s: Settings, v = 0, q = false
        init(_ s: Settings) { self.s = s }
        func set(_ n: Settings) { lock.withLock { s = n; v += 1 } }
        var now: (Settings, Int) { lock.withLock { (s, v) } }
        private var on = true, wanted: (name: String, channel: Int)?, help = false
        var enabled: Bool { get { lock.withLock { on } } set { lock.withLock { on = newValue; v += 1 } } }
        var pick: (name: String, channel: Int)? { get { lock.withLock { wanted } } set { lock.withLock { wanted = newValue } } }
        var helped: Bool { get { lock.withLock { help } } set { lock.withLock { help = newValue } } }
        private var work: Firmware?
        var job: Firmware? { get { lock.withLock { work } } set { lock.withLock { work = newValue; v += 1 } } }
        var quitting: Bool { get { lock.withLock { q } } set { lock.withLock { q = newValue; v += 1 } } }
    }

    init(slot: Int = 0) {
        self.slot = slot
        func saved(_ k: String) -> Settings? { UserDefaults.standard.data(forKey: k).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) } }
        var s = saved(slot == 0 ? "settings" : "settings2") ?? Settings()
        // The second board starts on the band the first one isn't on.
        if slot == 1, saved("settings2") == nil { s.mhz = (saved("settings")?.mhz ?? 2437) < 3000 ? 5220 : 2437 }
        s.running = true; s.mhz = Band.snap(s.mhz); s.tvMHz = Band.snap(s.tvMHz)
        settings = s; box = Box(s); box.enabled = slot == 0; worker = Worker(box: box, scope: scope, slot: slot); worker.engine = self
        worker.start()
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [box, worker] _ in
            box.quitting = true; _ = worker.done.wait(timeout: .now() + 2)
        }
    }
}

/// Owns the board. Everything here runs on one background thread.
final class Worker: Thread {
    weak var engine: Engine?
    let done = DispatchSemaphore(value: 0)
    private let box: Engine.Box, scope: Scope
    private var frames = 0, since = 0.0, last = 0.0, gaps: [(Double, Double)] = [], baseRetries = 0
    private let slot: Int
    private var path: String?
    init(box: Engine.Box, scope: Scope, slot: Int) { self.box = box; self.scope = scope; self.slot = slot; super.init(); name = "radio \(slot)"; qualityOfService = .userInitiated }

    private func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
    private func ui(_ f: @escaping @MainActor (Engine) -> Void) { DispatchQueue.main.async { [weak engine] in if let engine { MainActor.assumeIsolated { f(engine) } } } }

    override func main() {
        var radio: Radio?
        func letGo() { radio?.close(); radio = nil; Ports.free(path); path = nil }
        while !box.quitting {
            if let f = box.job {
                let old = path; letGo(); ui { $0.connected = false; $0.decodes = false; $0.problem = nil; $0.status = "Installing firmware…" }
                install(f, on: old); box.job = nil
            }
            guard box.enabled else {
                if radio != nil { letGo(); ui { $0.connected = false; $0.decodes = false; $0.problem = nil; $0.status = "Looking for a board…" } }
                Thread.sleep(forTimeInterval: 0.1); continue
            }
            guard let r = radio else {
                do {
                    guard let (p, port) = try Ports.open() else { let t = slot == 0 ? "Plug in an ESP32-C5 board" : "Plug in a second board"; ui { $0.status = t; $0.connected = false; $0.problem = nil }; Thread.sleep(forTimeInterval: 0.5); continue }
                    path = p; let n = try Radio(link: port); radio = n; baseRetries = 0; let can = n.decodesWiFi
                    let fw = n.firmware.isEmpty ? n.identity : "Firmware " + n.firmware.split(separator: " ")[0], lim = n.limits
                    ui { $0.status = "Connected"; $0.connected = true; $0.firmware = fw; $0.limits = lim; $0.problem = nil; $0.decodes = can }
                } catch { letGo(); let m = error.localizedDescription; ui { $0.status = "Can’t use the board yet"; $0.connected = false; $0.problem = m }; Thread.sleep(forTimeInterval: 1) }
                continue
            }
            let (s, v) = box.now
            do {
                resetMeters(); baseRetries = r.retries
                guard s.running else { while same(v) { Thread.sleep(forTimeInterval: 0.05) }; continue }
                switch s.mode {
                case .spectrum: labeler = Labeler(); scope.begin(s.gapFree ? "lines" : "snapshots"); s.gapFree ? try gapFree(r, s, v) : try snapshots(r, v)
                case .panorama: scope.begin("panorama"); try panorama(r, s, v)
                case .tv: try tv(r, s, v)
                case .bluetooth: try bluetooth(r, s, v)
                case .wifi: slot == 0 ? try wifi(r, s, v) : try listen(r, v)
                }
                ui { $0.problem = nil }
            } catch SoupError.disconnected {
                letGo(); ui { $0.connected = false; $0.decodes = false; $0.status = "Board unplugged" }
            } catch {
                let m = error.localizedDescription; ui { $0.problem = m }
                Thread.sleep(forTimeInterval: 0.5)
                do { try r.sync() } catch { letGo() }
            }
        }
        letGo(); done.signal()
    }

    private func install(_ f: Firmware, on old: String?) {
        do {
            guard let (p, port) = try Ports.open(prefer: old) else { throw SoupError.device("No free board. Close other programs that use it.") }
            defer { port.close(); Ports.free(p) }
            var shown = -1
            try Flasher(link: port).install(f) { k in
                let c = Int(k * 100); if c != shown { shown = c; ui { $0.installing = k; $0.installNote = "Installing…" } }
            }
            Thread.sleep(forTimeInterval: 2.5)   // the board starts up
            ui { $0.installing = nil; $0.installNote = "Installed \(f.version)" }
        } catch { let m = error.localizedDescription; ui { $0.installing = nil; $0.installNote = m; $0.installFailed = true } }
    }

    // MARK: meters
    private func resetMeters() { frames = 0; since = now(); last = since; gaps = []; ui { $0.rateText = ""; $0.worstGap = 0; $0.retries = 0 } }
    private func beat(_ unit: String, count: Int = 1, retries: Int) {
        let t = now(); frames += count; gaps.append((t, t - last)); last = t
        guard t - since >= 0.5 else { return }
        gaps.removeAll { $0.0 < t - 10 }
        let text = String(format: "%.0f %@", Double(frames) / (t - since), unit), worst = gaps.map(\.1).max() ?? 0
        frames = 0; since = t; ui { $0.rateText = text; $0.retries = retries; $0.worstGap = worst }
    }
    private func same(_ v: Int) -> Bool { box.now.1 == v }

    private var labeler = Labeler(), named = 0.0
    private let naming = DispatchQueue(label: "labels", qos: .utility)
    private func show(_ db: [Float], _ s: Settings) {
        let lo = Double(s.mhz) - Double(s.rate) / 2e6, width = Double(s.rate) / 1e6, t = now()
        scope.push(db, lo: lo, width: width); labeler.add(db, lo: lo, width: width, time: t)
        guard t - named > 0.5 else { return }
        named = t; let l = labeler
        naming.async { [self] in let found = l.labels(); ui { $0.label(found, lo: lo, width: width) } }
    }

    // MARK: modes
    private func snapshots(_ r: Radio, _ start: Int) throws {
        let fft = Spectrum(size: Scope.columns); var v = start, s = box.now.0
        var tally = PacketTally(), polled = 0.0, told = 0.0, tuned = 0
        if r.decodesWiFi { try r.collectPackets(true) }
        defer { if r.decodesWiFi { try? r.collectPackets(false) }; ui { $0.decoded = nil } }
        while true {
            if !same(v) {   // small changes such as tuning do not restart the run
                let (n, nv) = box.now
                guard n.mode == .spectrum, !n.gapFree, n.running, box.enabled, box.job == nil, !box.quitting else { return }
                s = n; v = nv
            }
            show(fft.db(try r.capture(s.tuning, samples: 4096, rate: s.rate)), s)
            if r.decodesWiFi, now() - polled > 0.03 {
                polled = now(); let p = try r.packets()
                // The first batch after tuning may still hold packets from the old frequency.
                tally.add(tuned == s.mhz ? p : [], mhz: s.mhz, time: polled); tuned = s.mhz
                if polled - told > 0.5 { told = polled; let sum = tally.summary; ui { if $0.decoded != sum { $0.decoded = sum } } }
            }
            beat("frames/s", retries: r.retries - baseRetries)
        }
    }
    private func gapFree(_ r: Radio, _ s: Settings, _ v: Int) throws {
        let n = 256; var peak = [UInt8](repeating: 0, count: n), due = now(), bad = 0
        _ = try r.spectrogram(s.tuning, rate: s.rate, nfft: n, navg: 4, stride: 4, tick: { bad = $0.crcErrors + $0.missedFrames; return same(v) }) { b in
            for l in b.lines { let o = l.startIndex; for k in 0..<n where l[o + k] > peak[k] { peak[k] = l[o + k] } }
            beat("lines/s", count: b.lines.count, retries: bad)
            if now() >= due { due = max(due + 1 / 60, now() - 0.05); show(peak.map { Float($0) / 2 - 110 }, s); peak = [UInt8](repeating: 0, count: n) }
        }
    }
    private func panorama(_ r: Radio, _ s: Settings, _ v: Int) throws {
        let gain = s.tuning.gain
        while same(v) {
            var row = [Float](repeating: -999, count: Scope.columns)
            // Each step is 80 MHz wide. Keep only the flat middle: 40 MHz at 2.4 GHz, 20 MHz at 5 GHz, where the filter is narrower.
            for (base, (a, b), step) in [(0, (2130, 2730), 40), (600, (4790, 5990), 20)] {
                try r.sweep(from: a + step / 2, to: b - step / 2, step: step, gain: gain) { mhz, db in
                    let n = db.count, half = n * step / 160
                    for k in n / 2 - half..<n / 2 + half where abs(k - n / 2) > 1 {
                        let f = Double(mhz) + (Double(k) + 0.5) / Double(n) * 80 - 40, x0 = Int((f - Double(a) + Double(base)) / 1800 * 1024)
                        for x in max(0, x0)...min(1023, max(0, x0) + 1) { row[x] = max(row[x], db[k]) }
                    }
                    return same(v)
                }
                if !same(v) { return }
            }
            var fill: Float = row.first { $0 > -900 } ?? -999
            for k in row.indices { if row[k] > -900 { fill = row[k] } else { row[k] = fill } }
            scope.push(row, lo: 0, width: Band.total, panorama: true); beat("sweeps/s", retries: r.retries - baseRetries)
        }
    }
    private func tv(_ r: Radio, _ s: Settings, _ v: Int) throws {
        var pic = VideoPicture(), shown = now(), locked = false, bad = 0, lines = 0; ui { $0.picture = nil; $0.videoNote = "Searching…" }
        let gain = s.autoGain ? 60 : s.gain   // the hardware AGC would change the level inside lines
        _ = try r.video(Tuning(mhz: s.tvMHz - 2, gain: .manual(gain)), standard: Radio.Standard(rawValue: s.standard) ?? .auto, tick: { bad = $0.crcErrors + $0.missedFrames; return same(v) }) { b in
            pic.add(b); lines += b.lines.count; locked = b.locked
            beat("lines/s", count: b.lines.count, retries: bad)
            guard now() - shown > 1 / 30 else { return }
            shown = now(); let img = locked ? Self.image(pic) : nil, note = locked ? (b.ntsc ? "NTSC" : "PAL") + (b.verticalLock ? "" : " (no vertical sync)") : "No picture on \(s.tvMHz) MHz"
            ui { $0.picture = img; $0.videoNote = note }
        }
    }
    private static func image(_ p: VideoPicture) -> CGImage? {
        CGDataProvider(data: Data(p.pixels) as CFData).flatMap { CGImage(width: p.width, height: p.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: p.width, space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: [], provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }
    /// Listens on every Wi-Fi channel in turn. A fixed gain keeps the levels comparable.
    private func wifi(_ r: Radio, _ s: Settings, _ v: Int) throws {
        var survey = ChannelSurvey(), shown = now(); let gain = Gain.manual(s.autoGain ? 60 : s.gain), began = now()
        ui { $0.channels = []; $0.surveySeconds = 0 }
        startTraffic(); var passes = 0; if r.decodesWiFi { try r.collectPackets(true) }
        defer { if r.decodesWiFi { try? r.collectPackets(false) } }
        while same(v) {
            for (a, b) in ChannelSurvey.sweeps {
                try r.sweep(from: a, to: b, step: 20, gain: gain) { mhz, db in
                    survey.add(step: mhz, db: db, time: now())
                    let quiet = db.sorted()[db.count / 2], n = db.count
                    for m in -10..<10 { let k = n / 2 + m * n / 80; if abs(k - n / 2) > 1 { scope.hear(mhz + m, level: db[k] - quiet - 6) } }
                    return same(v)
                }
                if !same(v) { return }
            }
            passes += 1
            // One board takes turns, once there are enough listens to show the channels.
            if r.decodesWiFi, !box.helped, passes > ChannelSurvey.enough { try stay(r) }
            beat("passes/s", retries: r.retries - baseRetries)
            if now() - shown > 0.5 { shown = now(); let list = survey.readings(time: shown), t = Int(min(ChannelSurvey.window, shown - began)); ui { $0.channels = list; $0.surveySeconds = t } }
        }
    }
    // Packets, in Wi-Fi mode.
    private var traffic = Traffic(), stays = 0, scanned = 0, reported = 0.0
    private func startTraffic() { traffic = Traffic(); stays = 0; scanned = 0; ui { $0.heard = []; $0.share = .init() } }
    /// Listens on one channel for a moment: mostly the chosen network's, otherwise each in turn. 120 ms is enough to hear almost every router nearby.
    private func stay(_ r: Radio) throws {
        let all = ChannelSurvey.low + ChannelSurvey.high, pick = box.pick; stays += 1
        let (channel, mhz): (Int, Int), long: Bool
        if let pick, stays % 4 != 0, let c = all.first(where: { $0.0 == pick.channel }) { (channel, mhz) = c; long = true } else { (channel, mhz) = all[scanned % all.count]; scanned += 1; long = false }
        try r.apply(Tuning(mhz: mhz)); _ = try r.packets()   // what came in before tuning belongs elsewhere
        let end = now() + (long ? 0.25 : 0.12)
        while now() < end { Thread.sleep(forTimeInterval: 0.02); traffic.add(try r.packets(), channel: channel, time: now()) }
        guard now() - reported > 0.5 else { return }
        reported = now(); let list = traffic.networks, share = pick.map { traffic.share(name: $0.name, channel: $0.channel) } ?? .init()
        ui { if $0.heard != list { $0.heard = list }; if $0.share != share { $0.share = share } }
    }
    /// The second board's part in Wi-Fi mode.
    private func listen(_ r: Radio, _ v: Int) throws {
        startTraffic()
        guard r.decodesWiFi else { while same(v) { Thread.sleep(forTimeInterval: 0.05) }; return }
        try r.collectPackets(true); defer { try? r.collectPackets(false) }
        while same(v) { try stay(r); beat("channels/s", retries: r.retries - baseRetries) }
    }
    private func bluetooth(_ r: Radio, _ s: Settings, _ v: Int) throws {
        var found: [String: Device] = [:], k = 0, bad = 0, shown = now(); let gain = s.autoGain ? 60 : s.gain
        while same(v) {
            let (ch, mhz) = Radio.bleChannels[k % 3], end = now() + 2; k += 1; ui { $0.bleMHz = mhz }
            _ = try r.ble(channel: ch, mhz: mhz, gain: gain, tick: { st in
                bad = st.crcErrors + st.missedFrames
                if now() - shown > 0.5 { shown = now(); let list = found.values.filter { $0.seen.timeIntervalSinceNow > -60 }.sorted { $0.id < $1.id }; ui { $0.devices = list } }
                return same(v) && now() < end
            }) { p in
                beat("packets/s", retries: bad)
                guard let a = Advert(pdu: p.bytes) else { return }
                var d = found[a.address] ?? Device(advert: a, rssi: p.rssi, packets: 0, seen: Date())
                d.advert.name = a.name ?? d.advert.name; d.advert.company = a.company ?? d.advert.company; if !a.services.isEmpty { d.advert.services = a.services }
                d.rssi = d.rssi * 0.7 + p.rssi * 0.3; d.packets += 1; d.seen = Date(); d.history.append(p.rssi); if d.history.count > 60 { d.history.removeFirst() }; found[a.address] = d
            }
        }
    }
}
