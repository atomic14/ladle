import CoreLocation
import CoreWLAN
import SoupKit
import SwiftUI

/// Networks this Mac's own Wi-Fi can see. Names need Location access; channels and strengths don't.
@MainActor final class Networks: NSObject, ObservableObject, CLLocationManagerDelegate {
    struct Network: Identifiable, Equatable { var id: String, name: String?, channel: Int, width: Int, lo: Int, hi: Int, rssi: Int }
    @Published private(set) var list: [Network] = []
    @Published private(set) var scanning = false
    @Published private(set) var problem: String?
    @Published private(set) var macChannel: Int?
    /// Channels this Mac may use where it is. Empty until the first scan.
    @Published private(set) var allowed = Set<Int>()
    @Published private(set) var access = CLAuthorizationStatus.notDetermined
    private let location = CLLocationManager()
    private var last = Date.distantPast
    override init() { super.init(); location.delegate = self; access = location.authorizationStatus }
    var named: Bool { access == .authorizedAlways }
    func askForNames() { if access == .notDetermined { location.requestWhenInUseAuthorization() } }
    nonisolated func locationManagerDidChangeAuthorization(_ m: CLLocationManager) {
        let s = m.authorizationStatus
        DispatchQueue.main.async { MainActor.assumeIsolated { let changed = s != self.access; self.access = s; if changed && self.named { self.scan() } } }
    }
    func scanIfOld() { if last.timeIntervalSinceNow < -60 { scan() } }
    func scan() {
        guard !scanning else { return }
        scanning = true; last = Date()
        DispatchQueue.global(qos: .utility).async {
            var found: [String: Network] = [:], problem: String?, own: Int?, allowed = Set<Int>()
            if let wifi = CWWiFiClient.shared().interface(), wifi.powerOn() {
                if let c = wifi.wlanChannel(), c.channelBand != .band6GHz { own = c.channelNumber }
                allowed = Set((wifi.supportedWLANChannels() ?? []).filter { $0.channelBand != .band6GHz }.map(\.channelNumber))
                do {
                    for (k, n) in try wifi.scanForNetworks(withSSID: nil).enumerated() {
                        guard let c = n.wlanChannel, c.channelBand != .band6GHz else { continue }   // the board can't receive 6 GHz
                        let width = switch c.channelWidth { case .width40MHz: 40; case .width80MHz: 80; case .width160MHz: 160; default: 20 }
                        guard let s = ChannelSurvey.span(channel: c.channelNumber, width: width, above: Self.second(n.informationElementData)) else { continue }
                        // One router often sends several copies of a name.
                        let id = n.ssid.map { "\($0)|\(c.channelNumber)|\(width)" } ?? "\(k)"
                        if (found[id]?.rssi ?? -999) < n.rssiValue { found[id] = Network(id: id, name: n.ssid, channel: c.channelNumber, width: width, lo: s.lo, hi: s.hi, rssi: n.rssiValue) }
                    }
                } catch { problem = "This Mac couldn’t scan for networks." }
            } else { problem = "Turn on this Mac’s Wi-Fi to see nearby networks." }
            let list = found.values.sorted { ($0.rssi, $1.id) > ($1.rssi, $0.id) }, p = problem, o = own, may = allowed
            DispatchQueue.main.async { MainActor.assumeIsolated { self.scanning = false; self.problem = p; self.macChannel = o; self.allowed = may; if p == nil { self.list = list } } }
        }
    }
    /// Reads the HT Operation element: is the second 20 MHz above or below the main channel?
    nonisolated private static func second(_ d: Data?) -> Bool? {
        guard let b = d.map(Array.init) else { return nil }
        var i = 0
        while i + 1 < b.count { let n = Int(b[i + 1]); guard i + 2 + n <= b.count else { return nil }
            if b[i] == 61, n >= 2 { return b[i + 3] & 3 == 1 ? true : b[i + 3] & 3 == 3 ? false : nil }
            i += 2 + n }
        return nil
    }
}

extension Networks {
    /// Draws each network as a labelled bar as wide as the spectrum it uses, strongest first. Returns how many didn't fit.
    static func draw(_ list: [Network], in c: GraphicsContext, hidden: Bool, lanes: Int, height: CGFloat, y: (Int) -> CGFloat, x: (Double) -> CGFloat) -> Int {
        var rows = [[(CGFloat, CGFloat)]](repeating: [], count: lanes), left = 0
        for n in list {
            let a = x(Double(n.lo)) + 1, b = x(Double(n.hi)) - 1
            guard b - a > 12 else { continue }
            guard let r = rows.firstIndex(where: { $0.allSatisfy { b < $0.0 || a > $0.1 } }) else { left += 1; continue }
            rows[r].append((a, b))
            let box = CGRect(x: a, y: y(r), width: b - a, height: height), k = max(0, min(1, Double(n.rssi + 90) / 50))
            c.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(Theme.text.opacity(0.10 + 0.24 * k)))
            let t = n.name.map { $0.isEmpty ? "Hidden network" : hidden ? String($0.prefix(1)) + "•••••" : $0 } ?? "\(n.width) MHz"
            var inner = c; inner.clip(to: Path(box.insetBy(dx: 4, dy: 0)))
            let words = inner.resolve(Text(t).font(.system(size: 11, weight: .medium)).foregroundColor(Theme.text.opacity(0.65 + 0.35 * k))), fits = words.measure(in: CGSize(width: 500, height: 20)).width < box.width - 8
            inner.draw(words, at: CGPoint(x: fits ? box.midX : box.minX + 4, y: box.midY), anchor: fits ? .center : .leading)
        }
        return left
    }
}
