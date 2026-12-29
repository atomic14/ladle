import SwiftUI

struct ScopeView: View {
    @EnvironmentObject var e: Engine
    @EnvironmentObject var nets: Networks
    @AppStorage("showNetworks") private var showNetworks = false
    @AppStorage("hideIdentities") private var hidden = true
    @AppStorage("showLabels") private var showLabels = true
    @State private var viewport = Viewport()
    @State private var hover: CGPoint?
    @State private var dragStart: Int?
    private static let axis: CGFloat = 26, channels: CGFloat = 24
    private var panorama: Bool { e.settings.mode == .panorama }
    private var rowHeight: Double { panorama ? 5 : 1 }
    private var target: (Double, Double) { panorama ? (0, Band.total) : (Double(e.settings.mhz) - Double(e.settings.rate) / 2e6, Double(e.settings.rate) / 1e6) }
    private func mhz(_ x: Double, _ v: (lo: Double, width: Double)) -> Double { let p = v.lo + x * v.width; return panorama ? Band.mhz(p) : p }
    /// Horizontal position of a frequency, or nil when it isn't on screen.
    private func x(_ mhz: Double, _ v: (lo: Double, width: Double), _ w: CGFloat) -> CGFloat? {
        guard let p = panorama ? Band.position(mhz) : mhz else { return nil }
        let k = (p - v.lo) / v.width; return (0...1).contains(k) ? CGFloat(k) * w : nil
    }

    var body: some View {
        GeometryReader { g in
            let top = (g.size.height * 0.42).rounded()
            VStack(spacing: 0) {
                TimelineView(.animation(minimumInterval: 1 / 60)) { _ in Canvas { c, s in draw(&c, s) } }.frame(height: top)
                Waterfall(scope: e.scope, viewport: viewport, rowHeight: rowHeight)
                    .overlay(alignment: .topTrailing) { TimelineView(.periodic(from: .now, by: 0.5)) { _ in Canvas { c, s in times(&c, s) } }.allowsHitTesting(false) }
            }
            .overlay(alignment: .topLeading) { if let h = hover, dragStart == nil { Crosshair(point: h, size: g.size, text: reading(h, g.size)) } }
            .contentShape(Rectangle())
            .onContinuousHover { if case .active(let p) = $0 { hover = p } else { hover = nil } }
            .onTapGesture(count: 2) { p in
                var s = e.settings; s.mhz = Band.snap(Int(mhz(p.x / g.size.width, viewport.now()).rounded())); s.mode = .spectrum; e.settings = s
            }
            .gesture(DragGesture(minimumDistance: 4).onChanged { d in
                guard !panorama else { return }
                let from = dragStart ?? e.settings.mhz; dragStart = from
                let m = Band.snap(from - Int((d.translation.width / g.size.width * Double(e.settings.rate) / 1e6).rounded()), from: from)
                if m != e.settings.mhz { e.settings.mhz = m }
            }.onEnded { _ in dragStart = nil })
            .pointerStyle(panorama ? .default : dragStart == nil ? .grabIdle : .grabActive)
            .help(panorama ? "Double-click a signal to tune to it" : "Drag to tune. Double-click a signal to centre it.")
        }
        .background(Theme.base)
        .onAppear { viewport.set(lo: target.0, width: target.1, glide: 0) }
        .onChange(of: panorama) { viewport.set(lo: target.0, width: target.1, glide: 0) }
        .onChange(of: [target.0, target.1]) { viewport.set(lo: target.0, width: target.1, glide: dragStart == nil ? 0.35 : 0.08) }
        .accessibilityElement().accessibilityLabel("Spectrum and waterfall").accessibilityIdentifier("scope")
        .overlay(alignment: .topLeading) { if showLabels, !panorama { SignalTags(viewport: viewport, top: Self.channels + 8 + (showNetworks ? 4 * 18 : 0)) } }
    }

    private func reading(_ p: CGPoint, _ s: CGSize) -> String {
        let v = viewport.now(), f = mhz(p.x / s.width, v), n = e.scope.now, r = n.trace
        let k = Int((v.lo + p.x / s.width * v.width - Double(r.lo)) / Double(r.width) * Double(r.db.count))
        let level = r.db.indices.contains(k) ? String(format: "   %.0f dB", r.db[k]) : ""
        return String(format: "%.1f MHz", f) + level.replacingOccurrences(of: "-", with: "−")
    }

    private func draw(_ c: inout GraphicsContext, _ s: CGSize) {
        let v = viewport.now(), n = e.scope.now, w = s.width, bottom = s.height - Self.axis, lanes = showNetworks && !panorama ? 4 : 0, top = Self.channels + 8 + CGFloat(lanes) * 18 + (showLabels && !panorama ? SignalTags.height : 0), h = bottom - top
        c.fill(Path(CGRect(x: 0, y: 0, width: w, height: bottom)), with: .color(Theme.color(0)))
        c.fill(Path(CGRect(x: 0, y: bottom, width: w, height: Self.axis)), with: .color(Theme.raised))
        func label(_ t: String, _ x: CGFloat, _ y: CGFloat, _ anchor: UnitPoint = .center, _ color: Color = Theme.muted, _ size: CGFloat = 11) {
            c.draw(Text(t).font(.system(size: size, weight: .medium).monospacedDigit()).foregroundColor(color), at: CGPoint(x: x, y: y), anchor: anchor)
        }
        func vertical(_ x: CGFloat, _ a: CGFloat, _ b: CGFloat, _ color: Color, _ width: CGFloat = 1) {
            c.fill(Path(CGRect(x: x - width / 2, y: a, width: width, height: b - a)), with: .color(color))
        }
        // Frequency scale, shared by the trace above it and the waterfall below.
        let step = [1.0, 2, 5, 10, 20, 50, 100, 200].first { $0 / v.width * w >= 72 } ?? 500
        for r in panorama ? Band.ranges.map({ ($0.lo, $0.hi) }) : [(v.lo, v.lo + v.width)] {
            for f in stride(from: (r.0 / step).rounded(.up) * step, through: r.1, by: step) {
                guard let p = x(f, v, w) else { continue }
                vertical(p, 0, bottom, Theme.line.opacity(0.45))
                if p > 24, p < w - 24, !panorama || abs(p - w / 3) > 22 { label(String(format: "%.0f", f), p, bottom + Self.axis / 2, .center, Theme.text, 12) }
            }
        }
        // Trace. The fill uses the waterfall's colours, so it is also the key to them.
        if n.trace.db.count > 1, !n.floor.isNaN {
            let count = n.trace.db.count
            func level(_ d: Float) -> CGFloat { bottom - h * CGFloat(max(-0.2, min(1, (d - n.floor) / n.span))) }
            func path(_ d: [Float]) -> Path {
                Path { p in
                    p.addLines(d.indices.map { k in CGPoint(x: (Double(n.trace.lo) + (Double(k) + 0.5) / Double(count) * Double(n.trace.width) - v.lo) / v.width * w, y: level(d[k])) })
                }
            }
            for d in stride(from: (n.floor / 10).rounded(.up) * 10, to: n.floor + n.span, by: 10) {
                let y = level(d); guard y < bottom - 8, y > top + 4 else { continue }
                c.fill(Path(CGRect(x: 0, y: y, width: w, height: 1)), with: .color(Theme.line.opacity(0.45)))
            }
            let line = path(n.trace.db), box = line.boundingRect
            var area = line
            area.addLine(to: CGPoint(x: box.maxX, y: bottom)); area.addLine(to: CGPoint(x: box.minX, y: bottom)); area.closeSubpath()
            var plot = c; plot.clip(to: Path(CGRect(x: 0, y: 0, width: w, height: bottom)))
            plot.fill(area, with: .linearGradient(Theme.gradient(0.95), startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: bottom)))
            plot.stroke(path(n.peak), with: .color(Theme.text.opacity(0.28)), lineWidth: 1)
            plot.stroke(line, with: .color(Theme.text.opacity(0.92)), style: .init(lineWidth: 1.25, lineJoin: .round))
            for d in stride(from: (n.floor / 10).rounded(.up) * 10, to: n.floor + n.span, by: 10) {
                let y = level(d); guard y < bottom - 8, y > top + 4 else { continue }
                c.fill(Path(roundedRect: CGRect(x: 6, y: y - 8, width: 46, height: 16), cornerRadius: 4), with: .color(Theme.base))
                label(String(format: "%.0f dB", d).replacingOccurrences(of: "-", with: "−"), 10, y, .leading)
            }
        }
        // Wi-Fi channels along the top.
        label("Wi-Fi", 10, Self.channels / 2 + 2, .leading)
        if panorama {
            for (name, a, b) in WiFi.groups {
                guard let p = x(a, v, w), let q = x(b, v, w) else { continue }
                c.fill(Path(roundedRect: CGRect(x: p, y: 5, width: q - p, height: 19), cornerRadius: 4), with: .color(Theme.raised)); label(name, (p + q) / 2, 14.5, .center, Theme.text)
            }
            vertical(w / 3, 0, s.height, Theme.base, 3)
        } else {
            if lanes > 0 {
                let seen = nets.list.filter { Double($0.hi) > v.lo && Double($0.lo) < v.lo + v.width }
                let left = Networks.draw(seen, in: c, hidden: hidden, lanes: lanes, height: 15, y: { Self.channels + 7 + CGFloat($0) * 18 }, x: { CGFloat(($0 - v.lo) / v.width) * w })
                if left > 0 { label("+\(left) weaker", 10, Self.channels + 14, .leading) }
            }
            for (number, f) in WiFi.low + WiFi.high {
                guard let p = x(Double(f), v, w), p > 58, p < w - 18 else { continue }
                let main = f > 3000 || [1, 6, 11].contains(number)
                guard main || 5 / v.width * w > 26 else { continue }
                label("\(number)", p, Self.channels / 2 + 2, .center, main ? Theme.text : Theme.muted, main ? 13 : 11)
                vertical(p, Self.channels, Self.channels + 5, main ? Theme.muted : Theme.line)
            }
        }
    }

    private func times(_ c: inout GraphicsContext, _ s: CGSize) {
        let n = e.scope.now, perSecond = n.rowsPerSecond * rowHeight
        guard perSecond > 1, let step = [1.0, 2, 5, 10, 20, 30, 60].first(where: { $0 * perSecond >= 64 }) else { return }
        for t in stride(from: step, to: s.height / perSecond, by: step) {
            let y = t * perSecond; guard y < min(s.height - 12, Double(n.received) * rowHeight) else { continue }
            c.fill(Path(CGRect(x: s.width - 8, y: y, width: 8, height: 1)), with: .color(Theme.text.opacity(0.7)))
            let t = c.resolve(Text(String(format: "%.0f s ago", t)).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundColor(Theme.text)), z = t.measure(in: s)
            c.fill(Path(roundedRect: CGRect(x: s.width - 18 - z.width, y: y - z.height / 2 - 1, width: z.width + 8, height: z.height + 2), cornerRadius: 4), with: .color(Theme.base.opacity(0.75)))
            c.draw(t, at: CGPoint(x: s.width - 14, y: y), anchor: .trailing)
        }
    }
}

private struct Crosshair: View {
    let point: CGPoint, size: CGSize, text: String
    var body: some View {
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Theme.text.opacity(0.45)).frame(width: 1).offset(x: point.x)
            Text(text).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(Theme.base).fixedSize()
                .padding(.horizontal, 8).padding(.vertical, 4).background(Theme.text, in: .rect(cornerRadius: 5))
                .offset(x: point.x > size.width - 190 ? point.x - 180 : point.x + 12, y: max(34, min(size.height - 40, point.y - 12)))
        }.allowsHitTesting(false)
    }
}
