import SoupKit
import SwiftUI

/// Tags above the trace that say what signals look like. Click one for the reason.
struct SignalTags: View {
    @EnvironmentObject var e: Engine
    @EnvironmentObject var nets: Networks
    let viewport: Viewport, top: CGFloat
    @State private var open: String?
    @State private var moving = false
    private static let lanes = 3, lane: CGFloat = 23
    static let height = CGFloat(lanes) * lane + 4
    private struct Placed: Identifiable { var label: SoupKit.Label, title: String, decoded: PacketTally.Summary?, tag: CGRect, a: CGFloat, b: CGFloat; var id: String { label.id } }

    var body: some View {
        GeometryReader { g in
            TimelineView(.animation(minimumInterval: 1 / 60, paused: !moving)) { _ in
                let list = place(g.size.width)
                ZStack(alignment: .topLeading) {
                    Color.clear.allowsHitTesting(false)
                    ForEach(list) { p in
                        UnevenRoundedRectangle(cornerRadii: .init(bottomLeading: 1.5, bottomTrailing: 1.5)).fill(Theme.text.opacity(p.label.sure ? 0.7 : 0.35))
                            .frame(width: max(3, p.b - p.a), height: 2).offset(x: p.a, y: p.tag.maxY).allowsHitTesting(false)
                        Button { open = p.id } label: {
                            Text(p.title).font(.system(size: 11, weight: .medium)).foregroundStyle(p.label.sure ? Theme.base : Theme.text).fixedSize()
                                .frame(width: p.tag.width, height: p.tag.height).background(p.label.sure ? Theme.text : Theme.line, in: .rect(cornerRadius: 4)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).pointerStyle(.link).accessibilityLabel(p.label.title + (p.decoded == nil ? "" : ", confirmed")).accessibilityIdentifier("tag")
                        .popover(isPresented: Binding(get: { open == p.id }, set: { if !$0, open == p.id { open = nil } }), arrowEdge: .bottom) { Reason(label: p.label, networks: p.label.networks(nets.list), decoded: p.decoded) }
                        .offset(x: p.tag.minX, y: p.tag.minY)
                    }
                    if e.settings.rate < Int(Labeler.widthForWiFi) * 1_000_000 {
                        Text("Wi-Fi labels need a 40 or 80 MHz view").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.muted).offset(x: 10, y: top + CGFloat(Self.lanes - 1) * Self.lane + 3).allowsHitTesting(false)
                    }
                }
            }
        }
        // Follow the plot while it glides to a new tuning; otherwise redraw only when the labels change.
        .task(id: [e.settings.mhz, e.settings.rate]) { moving = true; try? await Task.sleep(for: .seconds(0.6)); if !Task.isCancelled { moving = false } }
    }

    private func place(_ w: CGFloat) -> [Placed] {
        let v = viewport.now(); var out: [Placed] = [], rows = [[(CGFloat, CGFloat)]](repeating: [], count: Self.lanes)
        for l in e.labels.sorted(by: { ($0.order, $0.lo) < ($1.order, $1.lo) }) {
            let a = max(0, CGFloat((l.lo - v.lo) / v.width) * w), b = min(w, CGFloat((l.hi - v.lo) / v.width) * w)
            guard b > a else { continue }
            // Packets only count for a channel the board is tuned to the middle of.
            let decoded = e.decoded.flatMap { d in if case .wifi = l.kind, !l.aliased, abs(l.realMHz - Double(d.mhz)) <= 1 { d } else { nil } }
            let title = l.title + (decoded == nil ? "" : " ✓")
            let size = (title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium)]).width + 14
            let x = max(4, min(w - size - 4, (a + b - size) / 2)), used = (min(a, x) - 4, max(b, x + size) + 4)
            guard let r = rows.firstIndex(where: { $0.allSatisfy { used.1 < $0.0 || used.0 > $0.1 } }) else { continue }
            rows[r].append(used)
            out.append(Placed(label: l, title: title, decoded: decoded, tag: CGRect(x: x, y: top + CGFloat(r) * Self.lane, width: size, height: 17), a: a, b: b))
        }
        return out
    }
}

private struct Reason: View {
    let label: SoupKit.Label, networks: Int, decoded: PacketTally.Summary?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Text(label.reason + (networks > 0 ? " This Mac sees \(networks) network\(networks == 1 ? "" : "s") on it." : "")).font(.system(size: 13)).foregroundStyle(Theme.text)
            if let d = decoded {
                Text("Confirmed: the board decoded \(d.packets) Wi-Fi packet\(d.packets == 1 ? "" : "s") here in the last \(Int(PacketTally.window)) seconds" + (d.senders > 0 ? ", from \(d.senders) address\(d.senders == 1 ? "" : "es")" : "") + ". \(d.beacons) \(d.beacons == 1 ? "was a beacon" : "were beacons"), which routers send to announce themselves. The strongest was \(d.strongest) dBm.".replacingOccurrences(of: "-", with: "−"))
                    .font(.system(size: 13)).foregroundStyle(Theme.text).accessibilityIdentifier("decoded")
                Text("One router can use several addresses. Ladle counts packets without reading what’s in them.").font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
            if label.aliased { Text(label.aliasNote).font(.system(size: 13)).foregroundStyle(Theme.text) }
            if label.seen < 1 { Text("Seen in \(max(1, Int((label.seen * 100).rounded())))% of recent looks").font(.system(size: 12)).foregroundStyle(Theme.muted) }
        }.fixedSize(horizontal: false, vertical: true).frame(width: 290, alignment: .leading).padding(14).presentationBackground(Theme.raised)
    }
}

extension SoupKit.Label {
    /// Shape and place both fit. The rest say "probably".
    var sure: Bool { switch kind { case .wifi, .advertising: true; default: false } }
    var order: Int { switch kind { case .wifi: 0; case .advertising: 1; case .board, .steady: 2; case .narrow: 3; case .hopping: 4 } }
    var title: String {
        let t = switch kind {
        case .wifi(let n): "Wi-Fi ch \(n)"
        case .advertising: "Bluetooth LE advertising"
        case .hopping: "Probably Bluetooth"
        case .narrow: "Unknown bursts"
        case .board: "Probably the board"
        case .steady: "Steady signal"
        }
        guard aliased else { return t }
        if case .hopping = kind { return t + " (really \(abs(shift)) MHz \(shift > 0 ? "higher" : "lower"))" }
        return t + " (really at \(Int(realMHz)))"
    }
    var reason: String {
        switch kind {
        case .wifi(let n): "Bursts as wide as a Wi-Fi channel, centred on channel \(n)."
        case .advertising(let f): "Short, narrow bursts that keep coming back to \(f) MHz. That’s one of the three channels Bluetooth LE devices use to announce themselves."
        case .hopping: "Short, narrow bursts that jump around the 2.4 GHz band, as Bluetooth does. Zigbee and other small radios can look the same."
        case .narrow(let f): "Narrow bursts near \(f) MHz. Nothing Ladle knows of belongs here."
        case .board(let f): "A thin line that never stops, on an exact multiple of \(f % 40 == 0 ? 40 : 48) MHz. It’s most likely the board’s own clock, not something on the air."
        case .steady: String(format: "A thin line at %.1f MHz that never stops. It could be a transmitter or interference from electronics nearby.", realMHz)
        }
    }
    /// How far the real frequency is from where it appears: a whole number of sample rates.
    var shift: Int {
        let apart = realMHz - (lo + hi) / 2
        return Int(apart.rounded())
    }
    var aliasNote: String {
        let place = switch kind {
        case .advertising: "It’s really at \(Int(realMHz)) MHz"
        case .wifi: "It’s really around \(Int(realMHz)) MHz"
        default: "It’s really about \(abs(shift)) MHz \(shift > 0 ? "higher" : "lower")"
        }
        return place + ", just outside this view. The board can’t tell the two frequencies apart, so it shows up here as well. This is called aliasing. Tune towards the real frequency to see it in its proper place."
    }
    func networks(_ list: [Networks.Network]) -> Int {
        guard case .wifi = kind else { return 0 }
        return list.filter { Double($0.lo) < realMHz && Double($0.hi) > realMHz }.count
    }
}
