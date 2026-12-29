import AppKit
import SoupKit
import SwiftUI

/// Frequency digits and the dial: the band across the top of every mode.
struct Tuner: View {
    @EnvironmentObject var e: Engine
    @Binding var typing: Bool
    /// The other board, when both are showing.
    var other: Engine?
    private var tunable: Bool { [.spectrum, .tv].contains(e.settings.mode) }
    private var title: String {
        switch e.settings.mode {
        case .panorama: "1,800 MHz"
        case .wifi: "\(WiFi.low.count + WiFi.high.count) channels"
        default: "\(e.devices.count) \(e.devices.count == 1 ? "device" : "devices")"
        }
    }
    private var subtitle: String {
        switch e.settings.mode {
        case .panorama: "Everything the board can receive"
        case .wifi: e.channels.isEmpty ? "Listening…" : e.surveySeconds < 60 ? "Measured for \(e.surveySeconds) s so far" : "Measured over the last minute"
        default: e.bleMHz > 0 ? "Listening on \(String(e.bleMHz)) MHz" : "Bluetooth advertising"
        }
    }
    var body: some View {
        HStack(alignment: .center, spacing: 28) {
            if tunable { Readout(typing: $typing).frame(width: 226, alignment: .leading) }
            else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(Theme.readout(36)).foregroundStyle(Theme.text).contentTransition(.numericText())
                    Text(subtitle).font(.system(size: 13)).foregroundStyle(Theme.muted)
                }.frame(width: 226, alignment: .leading)
            }
            Dial(other: other)
        }
        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 14).frame(height: 104).background(Theme.base)
    }
}

struct Readout: View {
    @EnvironmentObject var e: Engine
    @Binding var typing: Bool
    @State private var text = ""
    @FocusState private var focused: Bool
    private var tv: Bool { e.settings.mode == .tv }
    private var value: Int { tv ? e.settings.tvMHz : e.settings.mhz }
    private func tune(_ m: Int) { let n = Band.snap(m, from: value); if tv { e.settings.tvMHz = n } else { e.settings.mhz = n } }
    private func commit() {
        if let v = Double(text.replacingOccurrences(of: ",", with: ".")), v > 0 { let m = Band.snap(Int((v < 10 ? v * 1000 : v).rounded())); if tv { e.settings.tvMHz = m } else { e.settings.mhz = m } }
        typing = false
    }
    private var name: String {
        if tv { for b in Channel.bands { if let c = b.1.first(where: { $0.mhz == value }) { return "\(b.0) \(c.name)" } }; return "Choose a channel" }
        return WiFi.channel(at: value).map { "Wi-Fi channel \($0)" } ?? "Choose a channel"
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if typing {
                    TextField("MHz", text: $text).textFieldStyle(.plain).focused($focused).onSubmit(commit).onExitCommand { typing = false }
                        .font(Theme.readout(58)).frame(width: 140, height: 62).accessibilityIdentifier("frequencyField")
                        .kerning(3.6).offset(x: 2)
                        .onAppear { text = String(value) }.task { focused = true }.onChange(of: focused) { if !focused { typing = false } }
                } else {
                    HStack(spacing: 0) {
                        ForEach([1000, 100, 10, 1], id: \.self) { place in Digit(digit: value / place % 10) { tune(value + $0 * place) } }
                    }
                    .accessibilityElement(children: .ignore).accessibilityLabel("Frequency").accessibilityValue("\(value) MHz").accessibilityIdentifier("frequency")
                    .accessibilityAdjustableAction { tune(value + ($0 == .increment ? 1 : -1)) }
                }
                Text("MHz").font(Theme.readout(22)).foregroundStyle(Theme.muted)
            }.foregroundStyle(Theme.text)
            Menu {
                if tv { ForEach(Channel.bands, id: \.0) { b in Menu(b.0) { ForEach(b.1, id: \.self) { c in Button("\(c.name)   \(String(c.mhz)) MHz") { e.settings.tvMHz = c.mhz } } } } }
                else {
                    Section("2.4 GHz") { ForEach(WiFi.low, id: \.0) { c in Button("Channel \(c.0)   \(String(c.1)) MHz") { e.settings.mhz = c.1 } } }
                    Section("5 GHz") { ForEach(WiFi.high, id: \.0) { c in Button("Channel \(c.0)   \(String(c.1)) MHz") { e.settings.mhz = c.1 } } }
                }
                Divider()
                Button("Enter frequency…") { typing = true }
            } label: { Text(name).font(.system(size: 13)) }
                .menuStyle(.borderlessButton).fixedSize().foregroundStyle(Theme.muted).accessibilityIdentifier("channel")
        }
    }
}

/// One digit. Scroll to change it, or click its upper or lower half.
private struct Digit: View {
    let digit: Int, change: (Int) -> Void
    @State private var hover = 0
    var body: some View {
        Text("\(digit)").font(Theme.readout(58)).frame(width: 34, height: 62)
            .background { if hover != 0 { RoundedRectangle(cornerRadius: 6).fill(Theme.raised) } }
            .overlay(alignment: hover > 0 ? .top : .bottom) { if hover != 0 { Image(systemName: hover > 0 ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .black)).foregroundStyle(Theme.muted).padding(.vertical, 1) } }
            .overlay { DigitPad(hover: $hover, change: change) }
            .help("Scroll or click to change this digit")
    }
}

private struct DigitPad: NSViewRepresentable {
    @Binding var hover: Int
    let change: (Int) -> Void
    func makeNSView(context: Context) -> Pad { Pad() }
    func updateNSView(_ v: Pad, context: Context) { v.change = change; v.hover = { if hover != $0 { hover = $0 } } }
    final class Pad: NSView {
        var change: (Int) -> Void = { _ in }, hover: (Int) -> Void = { _ in }
        private var travel = 0.0
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self))
        }
        private func half(_ e: NSEvent) -> Int { convert(e.locationInWindow, from: nil).y > bounds.midY ? 1 : -1 }
        override func mouseEntered(with e: NSEvent) { hover(half(e)) }
        override func mouseMoved(with e: NSEvent) { hover(half(e)) }
        override func mouseExited(with e: NSEvent) { hover(0); travel = 0 }
        override func mouseDown(with e: NSEvent) { change(half(e)) }
        override func scrollWheel(with e: NSEvent) {
            guard e.momentumPhase.isEmpty else { return }
            travel += e.hasPreciseScrollingDeltas ? e.scrollingDeltaY / 14 : e.scrollingDeltaY.sign == .minus ? -1 : e.scrollingDeltaY == 0 ? 0 : 1
            let n = Int(travel); if n != 0 { travel -= Double(n); change(n) }
        }
    }
}

/// Everything the board can receive, coloured by what has been heard there. Drag to tune.
struct Dial: View {
    @EnvironmentObject var e: Engine
    var other: Engine?
    private static let gap: CGFloat = 14, strip: CGFloat = 34
    private func x(_ mhz: Double, _ w: CGFloat) -> CGFloat {
        let scale: CGFloat = (w - Self.gap) / CGFloat(Band.total)
        if mhz <= 3500 { return CGFloat(max(0, min(600, mhz - 2130))) * scale }
        return CGFloat(600 + max(0, min(1200, mhz - 4790))) * scale + Self.gap
    }
    private func mhz(_ x: CGFloat, _ w: CGFloat) -> Int {
        let scale: CGFloat = (w - Self.gap) / CGFloat(Band.total), low: CGFloat = 600 * scale
        if x < low + Self.gap / 2 { return 2130 + Int(max(0, min(600, x / scale)).rounded()) }
        return 4790 + Int(max(0, min(1200, (x - low - Self.gap) / scale)).rounded())
    }
    private var windows: [(Double, Double)] {
        switch e.settings.mode {
        case .spectrum: let h = Double(e.settings.rate) / 2e6; return [(Double(e.settings.mhz) - h, Double(e.settings.mhz) + h)]
        case .tv: return [(Double(e.settings.tvMHz) - 5, Double(e.settings.tvMHz) + 5)]
        case .bluetooth: return Radio.bleChannels.map { (Double($0.1) - 1, Double($0.1) + 1) }
        case .panorama, .wifi: return []
        }
    }
    var body: some View {
        GeometryReader { g in
            TimelineView(.periodic(from: .now, by: 0.1)) { _ in Canvas { c, s in draw(&c, s) } }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    let m = mhz(d.location.x, g.size.width); var s = e.settings
                    if s.mode == .tv { s.tvMHz = m } else { s.mhz = m; if s.mode != .spectrum { s.mode = .spectrum } }
                    if s != e.settings { e.settings = s }
                })
        }
        .frame(height: 70).help("Drag to tune. Colours show signals heard so far.")
        .accessibilityElement().accessibilityLabel("Tuning dial").accessibilityIdentifier("dial")
    }
    private func draw(_ c: inout GraphicsContext, _ s: CGSize) {
        let y: CGFloat = 16, h = Self.strip, map = other.map { o in zip(e.scope.map, o.scope.map).map { max($0, $1) } } ?? e.scope.map
        for (r, name) in zip(Band.ranges, ["2.4 GHz", "5 GHz"]) {
            let a = x(r.lo, s.width), b = x(r.hi, s.width), rect = CGRect(x: a, y: y, width: b - a, height: h)
            var k = c; k.clip(to: Path(roundedRect: rect, cornerRadius: 5))
            k.fill(Path(rect), with: .color(Theme.raised))
            if let i = Self.image(map[Int(r.at)..<Int(r.at + r.hi - r.lo)]) { k.draw(Image(decorative: i, scale: 1).interpolation(.medium), in: rect) }
            c.draw(Text(name).font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.text), at: CGPoint(x: a, y: 7), anchor: .leading)
            for f in stride(from: (r.lo / 100).rounded(.up) * 100, through: r.hi, by: r.lo < 3000 ? 100 : 200) {
                let p = x(f, s.width); guard p > a + 14, p < b - 14 else { continue }
                c.fill(Path(CGRect(x: p, y: y + h + 2, width: 1, height: 4)), with: .color(Theme.muted))
                c.draw(Text(String(format: "%.0f", f)).font(.system(size: 11).monospacedDigit()).foregroundColor(Theme.muted), at: CGPoint(x: p, y: y + h + 13))
            }
        }
        if let o = other {
            let half = Double(o.settings.rate) / 2e6, a = x(Double(o.settings.mhz) - half, s.width), b = x(Double(o.settings.mhz) + half, s.width)
            c.stroke(Path(roundedRect: CGRect(x: a, y: y - 2, width: b - a, height: h + 4), cornerRadius: 4), with: .color(Theme.muted), lineWidth: 1)
        }
        for w in windows {
            let a = x(w.0, s.width), b = max(x(w.1, s.width), a + 3), r = CGRect(x: a, y: y - 2, width: b - a, height: h + 4)
            c.fill(Path(roundedRect: r, cornerRadius: min(4, r.width / 2)), with: .color(Theme.text.opacity(b - a < 12 ? 0.9 : 0.13)))
            c.stroke(Path(roundedRect: r, cornerRadius: min(4, r.width / 2)), with: .color(Theme.text), lineWidth: b - a < 12 ? 0 : 2)
        }
    }
    private static func image(_ m: ArraySlice<Float>) -> CGImage? {
        let px = m.flatMap { v -> [UInt8] in let a = min(1, v / 0.3), c = (Theme.heat(v) * a + Theme.rgb(0x1C2D36) * (1 - a)) * 255; return [UInt8(c.x), UInt8(c.y), UInt8(c.z), 255] }
        return CGDataProvider(data: Data(px) as CFData).flatMap { CGImage(width: m.count, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4 * m.count, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: $0, decode: nil, shouldInterpolate: true, intent: .defaultIntent) }
    }
}
