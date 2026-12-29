/// Collects video lines into an interlaced greyscale picture.
public struct VideoPicture {
    public private(set) var width = 48, height = 576, pixels = [UInt8](repeating: 0, count: 48 * 576), fields = 0
    private var free = 0, lastLine = 0
    public init() {}
    /// VideoPicture row for an ITU line number, or nil outside the active picture.
    public static func row(line: Int, ntsc: Bool) -> Int? {
        if ntsc {
            if (22...261).contains(line) { return (line - 22) * 2 }
            if (285...524).contains(line) { return (line - 285) * 2 + 1 }
        } else {
            if (23...310).contains(line) { return (line - 23) * 2 }
            if (336...623).contains(line) { return (line - 336) * 2 + 1 }
        }
        return nil
    }
    public mutating func add(_ b: Radio.VideoBlock) {
        let h = b.ntsc ? 480 : 576
        if b.width != width || h != height { width = b.width; height = h; pixels = [UInt8](repeating: 0, count: width * h); free = 0 }
        for l in b.lines {
            var r: Int
            if l.number > 0 {
                if l.number < lastLine { fields += 2 }
                lastLine = l.number
                guard let k = Self.row(line: l.number, ntsc: b.ntsc) else { continue }; r = k
            } else { r = free; free = (free + 2) % h; if free == 0 { fields += 1 } }   // no vertical sync yet: let it roll
            let o = r * width; r = o
            for v in l.pixels {   // 64 = black, 213 = white
                pixels[r] = UInt8(max(0, min(255, (Int(v) - 64) * 255 / 149))); r += 1
            }
        }
    }
}

public struct Channel: Hashable, Sendable {
    public var name: String, mhz: Int
    public static let bands: [(String, [Channel])] = [
        ("Raceband", "R", [5658, 5695, 5732, 5769, 5806, 5843, 5880, 5917]), ("Fatshark", "F", [5740, 5760, 5780, 5800, 5820, 5840, 5860, 5880]),
        ("Boscam A", "A", [5865, 5845, 5825, 5805, 5785, 5765, 5745, 5725]), ("Boscam B", "B", [5733, 5752, 5771, 5790, 5809, 5828, 5847, 5866]),
        ("Boscam E", "E", [5705, 5685, 5665, 5645, 5885, 5905, 5925, 5945]), ("Lowband", "L", [5362, 5399, 5436, 5473, 5510, 5547, 5584, 5621]),
        ("2.4 GHz AV", "AV", [2414, 2432, 2450, 2468]),
    ].map { (b, p, f) in (b, f.enumerated().map { Channel(name: "\(p)\($0.offset + 1)", mhz: $0.element) }) }
}
