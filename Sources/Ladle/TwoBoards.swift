import SoupKit
import SwiftUI

/// Which boards are in use, so two radio threads never open the same one.
enum Ports {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var taken = Set<String>()
    /// Opens the first free board, or returns nil when there is none.
    static func open(prefer: String? = nil) throws -> (String, SerialPort)? {
        try lock.withLock {
            var failure: Error?
            for path in SerialPort.boards().sorted(by: { ($0 == prefer ? 0 : 1, $0) < ($1 == prefer ? 0 : 1, $1) }) where !taken.contains(path) {
                do { let p = try SerialPort(path: path); taken.insert(path); return (path, p) } catch { failure = failure ?? error }
            }
            if let failure { throw failure }
            return nil
        }
    }
    static func free(_ path: String?) { if let path { lock.withLock { _ = taken.remove(path) } } }
}

/// One board's half of Spectrum when two are in use. Click it to point the controls at it.
struct Pane: View {
    @ObservedObject var e: Engine
    let selected: Bool, select: () -> Void
    private var title: String { "\(e.settings.mhz) MHz" + (WiFi.channel(at: e.settings.mhz).map { "   Wi-Fi channel \($0)" } ?? "") }
    var body: some View {
        VStack(spacing: 0) {
            Button(action: select) {
                HStack(spacing: 10) {
                    Text(title).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(selected ? Theme.text : Theme.muted)
                    Spacer()
                    Text(selected ? "Controls set this board" : "Click to control").font(.system(size: 11)).foregroundStyle(Theme.muted)
                }.lineLimit(1).padding(.horizontal, 12).frame(height: 28).background(selected ? Theme.line : Theme.raised).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : []).accessibilityIdentifier(selected ? "paneSelected" : "paneOther")
            if e.connected { ScopeView().simultaneousGesture(DragGesture(minimumDistance: 0).onChanged { _ in if !selected { select() } }) }
            else {
                VStack(spacing: 6) {
                    Text(e.status).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.text)
                    if let p = e.problem { Text(p).font(.system(size: 13)).foregroundStyle(Theme.muted).multilineTextAlignment(.center) }
                }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.environmentObject(e)
    }
}

/// Whose packets the board decodes: your network, everyone else, or can't tell.
struct TrafficStrip: View {
    /// The board that decodes.
    @ObservedObject var e: Engine
    let hidden: Bool
    @AppStorage("myNetwork") private var mine = ""
    @AppStorage("myChannel") private var channel = 0
    @AppStorage(Palette.key) private var palette = Palette.tomato
    private func shown(_ n: String) -> String { hidden ? String(n.prefix(1)) + "•••••" : n }
    private var parts: [(String, Int, Color)] { let s = e.share; return [("Yours", s.mine, Theme.color(0.84)), ("Other networks", s.others, Theme.color(0.55)), ("Can’t tell", s.unknown, Theme.line)] }
    var body: some View {
        HStack(spacing: 18) {
            if !e.decodes { Text("Seeing whose traffic is on a channel needs the Ladle firmware on the board.").foregroundStyle(Theme.muted) }
            else {
                Menu {
                    if e.heard.isEmpty { Text("Listening for networks…") }
                    ForEach(e.heard) { n in Button("\(shown(n.name))   channel \(n.channel)   \(String(n.rssi).replacingOccurrences(of: "-", with: "−")) dBm") { mine = n.name; channel = n.channel } }
                    if !mine.isEmpty { Divider(); Button("None") { mine = ""; channel = 0 } }
                } label: { Text(mine.isEmpty ? "Choose your network" : "\(shown(mine)) on channel \(channel)") }
                    .fixedSize().accessibilityIdentifier("myNetwork")
                if mine.isEmpty { Text("See how much of the traffic on your channel is yours. Other networks are only shown as one total.").foregroundStyle(Theme.muted) }
                else if e.share.total < 20 { Text("Listening on channel \(channel)…").foregroundStyle(Theme.muted) }
                else {
                    let total = Double(e.share.total)
                    Canvas { [palette] c, s in
                        _ = palette; var x: CGFloat = 0; c.clip(to: Path(roundedRect: CGRect(origin: .zero, size: s), cornerRadius: 4))
                        for p in parts { let w = s.width * CGFloat(Double(p.1) / total); c.fill(Path(CGRect(x: x, y: 0, width: w, height: s.height)), with: .color(p.2)); x += w }
                    }.frame(minWidth: 120, maxWidth: .infinity).frame(height: 18).accessibilityHidden(true)
                    ForEach(parts, id: \.0) { p in
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(p.2).frame(width: 10, height: 10)
                            Text("\(p.0) \(Int((Double(p.1) / total * 100).rounded()))%").foregroundStyle(Theme.text).monospacedDigit()
                        }.fixedSize()
                    }
                    Text("of \(e.share.total) packets").foregroundStyle(Theme.muted).monospacedDigit().fixedSize()
                        .help("Packets the board decoded in the last \(Int(Traffic.window)) seconds. It can’t decode the fastest ones, and long and short packets count the same, so this isn’t a share of airtime or data.")
                        .accessibilityIdentifier("share")
                }
            }
            Spacer(minLength: 0)
        }.font(.system(size: 13)).lineLimit(1).padding(.horizontal, 20).frame(height: 48).background(Theme.raised)
    }
}
