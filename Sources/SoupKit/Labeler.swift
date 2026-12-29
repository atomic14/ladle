import Foundation

/// Names signals from where they are, how wide they are and how they come and go. It never decodes anything.
public struct Label: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable, Hashable { case wifi(Int), advertising(Int), hopping, narrow(Int), board(Int), steady(Int) }
    public var kind: Kind
    /// Shown one sample rate away from its real frequency: signals just outside the view alias into it.
    public var aliased: Bool
    /// Where it appears, in MHz.
    public var lo: Double, hi: Double
    public var realMHz: Double
    /// Share of looks it was seen in.
    public var seen: Double
    public var id: String { "\(kind)\(aliased)" }
}

/// Feed it every spectrum; ask for labels now and then.
public struct Labeler: Sendable {
    public static let window = 4.0, enough = 40
    /// Below this a Wi-Fi channel fills the view, leaving no quiet part to compare it with.
    public static let widthForWiFi = 40.0
    static let slot = 0.5
    private var looks: [(time: Double, slots: [Float])] = [], fine: [[Float]] = []
    private var lo = 0.0, width = 0.0
    public init() {}

    public mutating func add(_ db: [Float], lo l: Double, width w: Double, time: Double) {
        if l != lo || w != width { lo = l; width = w; looks = []; fine = [] }
        let n = Int(w / Self.slot); guard n >= 8, db.count >= n else { return }
        looks.append((time, (0..<n).map { s in let a = s * db.count / n, b = (s + 1) * db.count / n; return db[a..<b].reduce(0, +) / Float(b - a) }))
        fine.append(db)
        let old = looks.prefix { $0.time < time - Self.window }.count
        if old > 0 { looks.removeFirst(old); fine.removeFirst(old) }
    }
    private static func rank(_ v: [Float], _ q: Double) -> Float { v.sorted()[min(v.count - 1, Int(Double(v.count) * q))] }

    /// Bursts in each look: position in slots, which may run past the right edge and carry on at the left.
    func bursts() -> [[(from: Int, count: Int)]] {
        guard let n = looks.first?.slots.count else { return [] }
        // Automatic gain moves whole spectra up and down, so levels are compared within each look.
        let level = looks.map { l in let m = Self.rank(l.slots, 0.4); return l.slots.map { $0 - m } }
        let quiet = (0..<n).map { s in Self.rank(level.map { $0[s] }, 0.2) }
        return level.map { l in
            let over = l.indices.map { l[$0] - quiet[$0] }, base = Self.rank(over, 0.35)
            var hot = over.map { $0 - base > 8 }
            guard hot.contains(true), let start = hot.firstIndex(of: false) else { return [] }
            for s in 0..<n where !hot[s] && hot[(s + n - 1) % n] && (hot[(s + 1) % n] || hot[(s + 2) % n]) { hot[s] = true }   // small notches
            var out: [(Int, Int)] = [], run = 0
            for k in 1...n { let s = (start + k) % n; if hot[s] { run += 1 } else if run > 0 { out.append(((s - run + n) % n, run)); run = 0 } }
            return out
        }
    }

    public func labels() -> [Label] {
        guard looks.count >= Self.enough else { return [] }
        let hi = lo + width, total = Double(looks.count)
        var wifi: [Int: Int] = [:], narrow: [Int: Int] = [:], out: [Label] = []
        for look in bursts() {
            var channels = Set<Int>(), spots = Set<Int>()
            for b in look {
                let w = Double(b.count) * Self.slot, centre = lo + (Double(b.from) + Double(b.count) / 2) * Self.slot
                let places = [centre, centre - width, centre + width]   // the first two can both be in view for a burst across the edge
                if w >= 8, w <= 24, width >= Self.widthForWiFi {
                    let near = (ChannelSurvey.low + ChannelSurvey.high).flatMap { c in places.map { (c, abs(Double(c.1) - $0)) } }.filter { $0.1 <= 2.5 }
                    // In view beats aliased when both fit.
                    if let best = near.min(by: { ($0.0.1 > Int(lo) && $0.0.1 < Int(hi) ? 0 : 1, $0.1) < ($1.0.1 > Int(lo) && $1.0.1 < Int(hi) ? 0 : 1, $1.1) }) { channels.insert(best.0.1) }
                } else if w <= 3 {
                    let f = centre >= hi ? centre - width : centre
                    spots.insert(Int(f.rounded()))
                }
            }
            for c in channels { wifi[c, default: 0] += 1 }
            for s in spots { narrow[s, default: 0] += 1 }
        }
        // Wi-Fi. Channels that overlap a busier one are left out.
        var kept: [Int] = []
        for (f, count) in wifi.sorted(by: { ($0.value, $1.key) > ($1.value, $0.key) }) where count >= 3 && !kept.contains(where: { abs($0 - f) < 15 }) {
            // Near the edge only part of the burst is seen, so ask for more of them.
            let inside = [0, -width, width].map { min(Double(f) + $0 - lo, hi - Double(f) - $0) }.max()!
            guard inside >= 5 || Double(count) >= total * 0.06 else { continue }
            kept.append(f); let number = (ChannelSurvey.low + ChannelSurvey.high).first { $0.1 == f }!.0
            for shift in [0, -width, width] {
                let a = max(lo, Double(f) - 10 + shift), b = min(hi, Double(f) + 10 + shift)
                if b - a >= 5 { out.append(Label(kind: .wifi(number), aliased: shift != 0, lo: a, hi: b, realMHz: Double(f), seen: Double(count) / total)) }
            }
        }
        let lines = steady()
        for l in lines { for s in [-1, 0, 1] where !(2401...2481).contains(l.realMHz) { narrow[Int(l.realMHz) + s] = nil } }   // a steady line flickers too
        out += narrowLabels(narrow, total) + lines
        return out.sorted { $0.lo < $1.lo }
    }

    private func narrowLabels(_ spots: [Int: Int], _ total: Double) -> [Label] {
        let hi = lo + width; var out: [Label] = [], left: [(shown: Int, real: Int, count: Int)] = []
        for (s, c) in spots {
            let f = Double(s), real = [f, f + width, f - width].first { $0 >= 2401 && $0 <= 2481 }
            if let real { left.append((s, Int(real), c)) } else if c >= 8, abs(f - (lo + hi) / 2) > 1 {   // the middle is the receiver's own offset
                out.append(Label(kind: .narrow(s), aliased: false, lo: f - 1, hi: f + 1, realMHz: f, seen: Double(c) / total)) }
        }
        // Bursts per MHz of ordinary hopping. The busiest spots may be advertising, so they don't count.
        let slots = max(1, Int(min(width, 80))), rest = left.map(\.count).sorted(by: >).dropFirst(min(10, slots / 3))
        let typical = Double(rest.reduce(0, +)) / Double(max(1, slots - min(10, slots / 3)))
        for (_, f) in Radio.bleChannels {
            for shift in [0, -width, width] where Double(f) + shift > lo && Double(f) + shift < hi {
                let at = Int(Double(f) + shift), here = left.filter { abs($0.shown - at) <= 1 }, count = here.map(\.count).reduce(0, +)
                // Hopping traffic lands here too, so it has to stand out.
                guard count >= 3, Double(count) > 9 * typical + 2 else { continue }
                left.removeAll { abs($0.shown - at) <= 1 }
                out.append(Label(kind: .advertising(f), aliased: shift != 0, lo: Double(at) - 1, hi: Double(at) + 1, realMHz: Double(f), seen: Double(count) / total))
            }
        }
        for aliased in [false, true] {
            let group = left.filter { ($0.shown != $0.real) == aliased }, count = group.map(\.count).reduce(0, +)
            guard count >= 6, group.count >= 4, let a = group.map(\.shown).min(), let b = group.map(\.shown).max() else { continue }
            out.append(Label(kind: .hopping, aliased: aliased, lo: Double(a), hi: Double(b), realMHz: Double(a + b) / 2 + Double(group[0].real - group[0].shown), seen: min(1, Double(count) / total)))
        }
        return out
    }

    /// Lines that never go away.
    private func steady() -> [Label] {
        guard let n = fine.first?.count, n >= 128 else { return [] }
        let some = Swift.stride(from: 0, to: fine.count, by: max(1, fine.count / 60)).map { fine[$0] }
        let floor = (0..<n).map { k in Self.rank(some.map { $0[k] }, 0.1) }, bin = width / Double(n), edge = max(3, n / 40)
        var out: [Label] = []
        for k in edge..<n - edge where abs(k - n / 2) > 2 {   // the middle is the receiver's own offset
            let around = floor[max(0, k - 25)...min(n - 1, k + 25)]
            guard floor[k] == floor[k - 3...k + 3].max(), floor[k] - Self.rank(Array(around), 0.5) > 5 else { continue }
            // Thin, too: a busy Bluetooth channel can look steady but is about 1 MHz wide.
            let side = max(3, Int((0.3 / bin).rounded(.up)))
            guard floor[k] - max(floor[max(0, k - side)], floor[min(n - 1, k + side)]) > 5 else { continue }
            // It has to stand out in nearly every look, not just on average.
            let above = some.map { $0[k] - Self.rank(Array($0[max(0, k - 25)...min(n - 1, k + 25)]), 0.5) }
            guard Self.rank(above, 0.1) > 4, Self.rank(above, 0.5) > 7 else { continue }
            let f = lo + (Double(k) + 0.5) * bin, near = max(0.1, bin * 1.5)
            // Seen at many multiples of both, with nothing else in common: the board's own clocks.
            let own = [40.0, 48].contains { abs(f - ($0 * (f / $0).rounded())) < near }
            out.append(Label(kind: own ? .board(Int(f.rounded())) : .steady(Int(f.rounded())), aliased: false, lo: f - 0.1, hi: f + 0.1, realMHz: own ? f.rounded() : f, seen: 1))
        }
        return out
    }
}
