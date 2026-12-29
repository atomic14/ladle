import SoupKit
import SwiftUI

/// How busy each Wi-Fi channel is, under the networks this Mac can see there.
struct ChannelsView: View {
    @EnvironmentObject var e: Engine
    @EnvironmentObject var nets: Networks
    /// The board that decodes packets.
    let decoder: Engine
    @AppStorage("hideIdentities") private var hidden = true
    private var note: String {
        if let p = nets.problem { return p }
        if nets.list.isEmpty { return nets.scanning ? "Looking for networks…" : "No networks found" }
        let names = !hidden && !nets.named ? nets.access == .notDetermined ? "" : "  Names need Location access for Ladle in System Settings." : ""
        return "\(nets.list.count) networks seen by this Mac." + names
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Text(note).foregroundStyle(Theme.text).lineLimit(1)
                Button("Scan again") { nets.scan() }.disabled(nets.scanning).accessibilityIdentifier("scan")
                Spacer()
                Toggle("Hide network names", isOn: $hidden).toggleStyle(.switch).tint(Theme.control).controlSize(.small).accessibilityIdentifier("hide")
                    .help("Most of these names belong to neighbours. Hide them before recording the screen.")
            }.font(.system(size: 13)).padding(.horizontal, 20).padding(.vertical, 10).background(Theme.raised)
            BandPanel(low: true, nets: nets, hidden: hidden)
            Rectangle().fill(Theme.line).frame(height: 1)
            BandPanel(low: false, nets: nets, hidden: hidden)
            TrafficStrip(e: decoder, hidden: hidden)
        }
        .background(Theme.color(0))
        .onChange(of: hidden) { if !hidden { nets.askForNames() } }
        .accessibilityElement(children: .contain).accessibilityIdentifier("channels")
    }
}

private struct BandPanel: View {
    @EnvironmentObject var e: Engine
    let low: Bool
    @ObservedObject var nets: Networks
    let hidden: Bool
    @AppStorage(Palette.key) private var palette = Palette.tomato
    @State private var hover: Int?
    @State private var chosen: Int?
    private var channels: [(Int, Int)] { low ? WiFi.low : WiFi.high }
    private var picks: [Int] { ChannelSurvey.quietest(e.channels, among: low ? [[1], [6], [11]] : ChannelSurvey.blocks.map { b in (0..<4).map { b + 4 * $0 } }.filter { nets.allowed.isEmpty || nets.allowed.isSuperset(of: $0) }) }
    /// The channels marked as the suggestion.
    private var suggested: [Int] { low ? (picks.count < 3 ? picks : []) : block.map { b in (0..<4).map { b + 4 * $0 } } ?? [] }
    /// Of the blocks that measure the same: no radar check first, then the fewest networks.
    private var block: Int? {
        func cost(_ b: Int) -> (Int, Int, Int) {
            let lo = 4990 + 5 * b
            return ((52...144).contains(b) ? 1 : 0, nets.list.filter { $0.lo < lo + 80 && $0.hi > lo }.count, b)
        }
        return picks.min { cost($0) < cost($1) }
    }
    private func name(_ b: Int) -> String { "\(b)–\(b + 12)" }
    private var headline: String {
        guard !picks.isEmpty else { return "Listening…" }
        if low {
            let s = picks.sorted().map(String.init)
            return s.count == 1 ? "Channel \(s[0]) is the quietest of 1, 6 and 11" : s.count == 2 ? "Channels \(s[0]) and \(s[1]) are about equally quiet" : "1, 6 and 11 are about equally busy"
        }
        let b = block!, radar = (52...144).contains(b) ? ". Routers must check for radar first" : ""
        return picks.count == 1 ? "\(name(b)) is the quietest 80 MHz block" + radar : "\(name(b)) is as quiet as any 80 MHz block" + radar
    }
    private var detail: String {
        guard let c = hover ?? chosen, let f = channels.first(where: { $0.0 == c })?.1 else { return nets.macChannel.map { m in channels.contains { $0.0 == m } ? "This Mac is on channel \(m), so its own traffic counts" : "" } ?? "" }
        var s = "Channel \(c)"
        if let r = e.channels.first(where: { $0.number == c }) { s += String(format: "   busy %.0f%% ± %.0f", r.busy * 100, max(1, r.margin * 100)) }
        let on = nets.list.filter { $0.lo < f + 10 && $0.hi > f - 10 }.count
        s += "   \(on) \(on == 1 ? "network" : "networks")"
        return s + (low ? "   overlaps \(max(1, c - 3))–\(min(13, c + 3))" : "")
    }

    // Frequency to screen. 5 GHz skips the stretch without channels.
    private static let gap: CGFloat = 26, left: CGFloat = 52, right: CGFloat = 20
    private func x(_ f: Double, _ w: CGFloat) -> CGFloat {
        let u = w - Self.left - Self.right
        if low { return Self.left + CGFloat((f - 2400) / 85) * u }
        let k = (u - Self.gap) / 570
        return Self.left + (f < 5400 ? CGFloat(min(f, 5330) - 5170) * k : CGFloat(160 + f - 5490) * k + Self.gap)
    }
    private func nearest(_ p: CGFloat, _ w: CGFloat) -> Int? { channels.min { abs(x(Double($0.1), w) - p) < abs(x(Double($1.1), w) - p) }?.0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(low ? "2.4 GHz" : "5 GHz").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.muted)
                Text(headline).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text).lineLimit(1).accessibilityIdentifier(low ? "quietLow" : "quietHigh")
                Spacer(minLength: 20)
                Text(detail).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.muted).lineLimit(1)
            }.padding(.horizontal, 20).padding(.top, 14).padding(.bottom, 8)
            GeometryReader { g in
                Canvas { [palette] c, s in _ = palette; draw(&c, s) }
                    .contentShape(Rectangle())
                    .onContinuousHover { if case .active(let p) = $0 { hover = nearest(p.x, g.size.width) } else { hover = nil } }
                    .onTapGesture(count: 2) { p in if let c = nearest(p.x, g.size.width), let f = channels.first(where: { $0.0 == c })?.1 { var s = e.settings; s.mhz = f; s.mode = .spectrum; e.settings = s } }
                    .simultaneousGesture(SpatialTapGesture().onEnded { t in let c = nearest(t.location.x, g.size.width); chosen = chosen == c ? nil : c })
                    .help("Click a channel to see what it overlaps. Double-click to watch it in Spectrum.")
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(e.channels.filter { r in channels.contains { $0.0 == r.number } }.map { "Channel \($0.number) \(Int(($0.busy * 100).rounded())) percent" }.joined(separator: ", "))
    }

    private func draw(_ c: inout GraphicsContext, _ s: CGSize) {
        func label(_ t: String, _ p: CGPoint, _ size: CGFloat = 11, _ color: Color = Theme.muted, _ weight: Font.Weight = .medium, _ anchor: UnitPoint = .center) {
            c.draw(Text(t).font(.system(size: size, weight: weight).monospacedDigit()).foregroundColor(color), at: p, anchor: anchor)
        }
        let w = s.width, axis: CGFloat = 30, bottom = s.height - axis, lane: CGFloat = 19, lanes = max(2, Int((bottom * 0.42) / lane)), base = CGFloat(lanes) * lane + 26, h = bottom - base
        let pitch = x(low ? 2417 : 5200, w) - x(low ? 2412 : 5180, w), focus = hover ?? chosen

        // What the chosen channel really covers.
        if let n = focus, let f = channels.first(where: { $0.0 == n })?.1 {
            let a = x(Double(f - 10), w), b = x(Double(f + 10), w)
            c.fill(Path(CGRect(x: a, y: 0, width: b - a, height: bottom)), with: .color(Theme.text.opacity(0.09)))
            for e in [a, b] { c.fill(Path(CGRect(x: e - 0.5, y: 0, width: 1, height: bottom)), with: .color(Theme.text.opacity(0.35))) }
        }
        // Networks, strongest nearest the bars.
        let left = Networks.draw(nets.list.filter { ($0.hi < 3000) == low }, in: c, hidden: hidden, lanes: lanes, height: lane - 3, y: { CGFloat(lanes - 1 - $0) * lane + 2 }, x: { x($0, w) })
        if left > 0 { label("+\(left) weaker", CGPoint(x: w - Self.right, y: 8), 11, Theme.muted, .medium, .trailing) }

        // Busy scale.
        let mine = e.channels.filter { r in channels.contains { $0.0 == r.number } }, peak = mine.map(\.busy).max() ?? 0, top = [0.2, 0.5, 1].first { peak <= $0 * 0.95 } ?? 1
        for k in 0...2 {
            let v = top * Double(k) / 2, y = bottom - h * CGFloat(k) / 2
            c.fill(Path(CGRect(x: Self.left - 6, y: y, width: w - Self.left - Self.right + 12, height: 1)), with: .color(Theme.line.opacity(k == 0 ? 1 : 0.5)))
            label("\(Int((v * 100).rounded()))%", CGPoint(x: Self.left - 12, y: y), 11, Theme.muted, .medium, .trailing)
        }
        for (n, f) in channels {
            let p = x(Double(f), w), bar = pitch * 0.72
            if let r = mine.first(where: { $0.number == n }) {
                let v = h * CGFloat(min(1, r.busy / top)), y = bottom - max(2, v)
                c.fill(Path(roundedRect: CGRect(x: p - bar / 2, y: y, width: bar, height: bottom - y), cornerRadii: .init(topLeading: 4, topTrailing: 4)), with: .color(Theme.color(Float(0.36 + 0.55 * min(1, r.busy * 2)))))
                label("\(Int((r.busy * 100).rounded()))", CGPoint(x: p, y: y - 9), 12, Theme.text, .semibold)
            }
            let y = bottom + axis / 2 + 1, pick = suggested.contains(n)
            if pick { c.fill(Path(roundedRect: CGRect(x: p - min(34, pitch - 3) / 2, y: y - 10, width: min(34, pitch - 3), height: 20), cornerRadius: 10), with: .color(Theme.text)) }
            label("\(n)", CGPoint(x: p, y: y), 13, pick ? Theme.base : n == focus ? Theme.text : Theme.muted, .semibold)
            if n == nets.macChannel { c.draw(Text(Image(systemName: "laptopcomputer")).font(.system(size: 10)).foregroundColor(Theme.text), at: CGPoint(x: p, y: bottom - h - 14)) }
        }
        label("Busy", CGPoint(x: Self.left - 12, y: base - 14), 11, Theme.muted, .medium, .trailing)
    }
}
