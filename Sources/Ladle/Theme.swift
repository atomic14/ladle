import SoupKit
import SwiftUI

/// Slate for the app; the chosen palette only for received signals.
enum Theme {
    static let base = Color(hex: 0x101C22), raised = Color(hex: 0x1C2D36), line = Color(hex: 0x2E434E)
    static let text = Color(hex: 0xE6ECEE), muted = Color(hex: 0x93A7B1), warning = Color(hex: 0xF6A13A)
    static let control = Color(hex: 0x3F86B5)
    /// The scheme in use. Set from the saved choice; everything that shows signal reads it when it draws.
    nonisolated(unsafe) static var palette = Palette.saved
    static func rgb(_ h: UInt32) -> SIMD3<Float> { SIMD3(Float(h >> 16 & 255), Float(h >> 8 & 255), Float(h & 255)) / 255 }
    static func heat(_ k: Float) -> SIMD3<Float> { palette.at(k) }
    static func color(_ k: Float) -> Color { let c = heat(max(0, min(1, k))); return Color(.sRGB, red: Double(c.x), green: Double(c.y), blue: Double(c.z)) }
    /// Strongest first, for filling downwards.
    static func gradient(_ opacity: Double) -> Gradient { Gradient(stops: palette.stops.map { .init(color: color($0.0).opacity(opacity), location: 1 - CGFloat($0.0)) }.reversed()) }
    /// DIN ships with macOS.
    static func readout(_ size: CGFloat) -> Font { .custom("DINAlternate-Bold", fixedSize: size) }
}
/// Signal level to colour. Each starts near black, so quiet parts sink into the window.
enum Palette: String, CaseIterable, Identifiable {
    case tomato = "Tomato", pea = "Pea", borscht = "Borscht", viridis = "Viridis", rainbow = "Rainbow", mono = "Black and white"
    var id: String { rawValue }
    static let key = "palette"
    static var saved: Palette { UserDefaults.standard.string(forKey: key).flatMap(Palette.init) ?? .tomato }
    var note: String {
        switch self {
        case .viridis: "Colour-blind friendly"
        case .rainbow: "The traditional radio look"
        default: ""
        }
    }
    /// Position, then sRGB.
    var stops: [(Float, UInt32)] {
        switch self {
        case .tomato: [(0, 0x0A1317), (0.28, 0x17323F), (0.48, 0x6E1D2E), (0.66, 0xDE3F1C), (0.84, 0xF6A13A), (1, 0xFFF3D6)]
        case .pea: [(0, 0x0A1317), (0.28, 0x14323A), (0.48, 0x1B5A45), (0.66, 0x4E9A3B), (0.84, 0xB5D65A), (1, 0xFBFFE0)]
        case .borscht: [(0, 0x0A1317), (0.28, 0x232A4A), (0.48, 0x5E1F63), (0.66, 0xC22A78), (0.84, 0xF58CA8), (1, 0xFFF0EE)]
        case .viridis: [(0, 0x0B0B1C), (0.2, 0x3B1A5C), (0.4, 0x3B528B), (0.6, 0x21918C), (0.8, 0x5EC962), (1, 0xFDE725)]
        case .rainbow: [(0, 0x02040F), (0.2, 0x0A1E78), (0.4, 0x0FA3C8), (0.55, 0x2FC25B), (0.7, 0xF5E13C), (0.86, 0xEE3B24), (1, 0xFFFFFF)]
        case .mono: [(0, 0x0A1317), (0.28, 0x2A363C), (0.6, 0x8A979D), (1, 0xFFFFFF)]
        }
    }
    func at(_ k: Float) -> SIMD3<Float> {
        let s = stops
        for (a, b) in zip(s, s.dropFirst()) where k <= b.0 { let t = max(0, (k - a.0) / (b.0 - a.0)); return Theme.rgb(a.1) * (1 - t) + Theme.rgb(b.1) * t }
        return Theme.rgb(s.last!.1)
    }
    var strip: LinearGradient { LinearGradient(stops: stops.map { .init(color: Color(hex: $0.1), location: CGFloat($0.0)) }, startPoint: .leading, endPoint: .trailing) }
}
extension Color { init(hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) } }

/// The two ranges the ESP32-C5 receives, laid end to end as 0..<1800.
enum Band {
    static let ranges = [(lo: 2130.0, hi: 2730.0, at: 0.0), (lo: 4790.0, hi: 5990.0, at: 600.0)], total = 1800.0
    static func mhz(_ v: Double) -> Double { v < 600 ? 2130 + v : 4790 + v - 600 }
    static func position(_ mhz: Double) -> Double? { ranges.first { mhz >= $0.lo && mhz <= $0.hi }.map { $0.at + mhz - $0.lo } }
    /// Nearest frequency the board receives. Crossing the gap in the direction of travel lands in the other range.
    static func snap(_ m: Int, from old: Int? = nil) -> Int {
        if m <= 2130 { return 2130 }
        if m >= 5990 { return 5990 }
        guard m > 2730, m < 4790 else { return m }
        if let old { return m > old ? (old >= 2730 || m - old >= 100 ? 4790 : 2730) : (old <= 4790 || old - m >= 100 ? 2730 : 4790) }
        return m - 2730 < 4790 - m ? 2730 : 4790
    }
}

enum WiFi {
    static let low = ChannelSurvey.low, high = ChannelSurvey.high
    static let groups = [("1–13", 2401.0, 2483.0), ("36–64", 5170.0, 5330.0), ("100–144", 5490.0, 5730.0), ("149–177", 5735.0, 5895.0)]
    static func channel(at mhz: Int) -> Int? { (low + high).first { $0.1 == mhz }?.0 }
}

/// Range shown by the plots. Changes glide; both plots ask for the same moment.
@MainActor final class Viewport {
    private var from = (0.0, 1.0), to = (0.0, 1.0), start = 0.0, glide = 0.0
    static func clock() -> Double { ProcessInfo.processInfo.systemUptime }
    func set(lo: Double, width: Double, glide g: Double) {
        guard to != (lo, width) else { return }
        from = now(); to = (lo, width); start = Self.clock(); glide = g
    }
    func now() -> (lo: Double, width: Double) {
        guard glide > 0 else { return to }
        let t = min(1, (Self.clock() - start) / glide), k = 1 - pow(1 - t, 3)
        return (from.0 + (to.0 - from.0) * k, from.1 + (to.1 - from.1) * k)
    }
}
