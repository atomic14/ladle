import Foundation

/// How much of the time each Wi-Fi channel carries energy, from many short listens.
/// A listen counts as busy when its power is 10 dB above that channel's own quiet level. It can't tell Wi-Fi from other transmitters.
public struct ChannelSurvey: Sendable {
    public static let low = (1...13).map { ($0, 2407 + 5 * $0) }
    public static let high = (Array(stride(from: 36, through: 64, by: 4)) + Array(stride(from: 100, through: 144, by: 4)) + Array(stride(from: 149, through: 177, by: 4))).map { ($0, 5000 + 5 * $0) }
    /// Sweeps that cover every channel, 20 MHz per step. 2.4 GHz is listed more often: more of its channels share a step.
    public static let sweeps = [(2417, 2477), (5180, 5320), (2417, 2477), (5500, 5720), (2417, 2477), (5745, 5885)]
    public static let threshold: Float = 10, window = 60.0, enough = 40
    /// 80 MHz blocks a router can use, by first channel. 52 to 144 need a radar check.
    public static let blocks = [36, 52, 100, 116, 132, 149]

    public struct Reading: Sendable, Equatable {
        public var number: Int, mhz: Int, busy: Double, looks: Int
        /// About 95% confidence, treating listens as independent.
        public var margin: Double { let p = max(busy, 1 / Double(max(looks, 1))); return 2 * (p * (1 - min(p, 0.99)) / Double(max(looks, 1))).squareRoot() }
    }
    private var looks: [Int: [(time: Double, power: Float)]] = [:]
    public init() {}

    /// `db` covers 80 MHz centred on `step`.
    public mutating func add(step: Int, db: [Float], time: Double) {
        let n = db.count, near = step < 3000 ? Self.low : Self.high
        for (number, mhz) in near where step < 3000 ? (mhz >= step - 10 && mhz < step + 10) : mhz == step {
            var p = 0.0
            for k in 0..<n where abs(k - n / 2) > 1 {   // skip the receiver's own spike in the middle
                if abs(Double(step) + (Double(k) + 0.5) / Double(n) * 80 - 40 - Double(mhz)) < 9 { p += pow(10, Double(db[k]) / 10) }
            }
            looks[number, default: []].append((time, Float(10 * log10(max(p, 1e-20)))))
        }
    }
    /// Channels with enough listens in the last minute.
    public mutating func readings(time: Double) -> [Reading] {
        for k in looks.keys { looks[k]!.removeAll { $0.time < time - Self.window } }
        var out: [Reading] = []
        for band in [Self.low, Self.high] {
            let quiet = band.compactMap { c -> (Int, Float)? in
                guard let l = looks[c.0], l.count >= Self.enough else { return nil }
                return (c.0, l.map(\.power).sorted()[l.count / 10])
            }
            guard !quiet.isEmpty else { continue }
            // A channel that is never quiet would hide itself, so its level may not sit far above its neighbours'.
            let typical = quiet.map(\.1).sorted()[quiet.count / 2]
            for (number, level) in quiet {
                let l = looks[number]!, limit = min(level, typical + 4) + Self.threshold
                out.append(Reading(number: number, mhz: band.first { $0.0 == number }!.1, busy: Double(l.filter { $0.power > limit }.count) / Double(l.count), looks: l.count))
            }
        }
        return out
    }
    /// Candidates that can't be told apart from the quietest one, quietest first. A block is as busy as its busiest channel.
    public static func quietest(_ readings: [Reading], among groups: [[Int]]) -> [Int] {
        let worst = groups.compactMap { g -> (Int, Reading)? in
            let r = readings.filter { g.contains($0.number) }
            return r.count == g.count ? r.max { $0.busy < $1.busy }.map { (g[0], $0) } : nil
        }.sorted { $0.1.busy < $1.1.busy }
        guard worst.count == groups.count, let best = worst.first else { return [] }
        return worst.filter { $0.1.busy - best.1.busy <= max(0.02, ($0.1.margin * $0.1.margin + best.1.margin * best.1.margin).squareRoot()) }.map(\.0)
    }
    /// Frequencies a network covers, from its main channel and width. `above` places the second half of a 40 MHz network on 2.4 GHz.
    public static func span(channel: Int, width: Int, above: Bool? = nil) -> (lo: Int, hi: Int)? {
        if (1...14).contains(channel) {
            let f = channel == 14 ? 2484 : 2407 + 5 * channel
            guard width == 40, let above else { return (f - 10, f + 10) }
            return above ? (f - 10, f + 30) : (f - 30, f + 10)
        }
        guard let run = [36, 100, 149].last(where: { channel >= $0 }), channel <= 177, (channel - run) % 4 == 0 else { return nil }
        let size = max(1, width / 20), first = run + (channel - run) / 4 / size * size * 4
        return (5000 + 5 * first - 10, 5000 + 5 * first - 10 + 20 * size)
    }
}
