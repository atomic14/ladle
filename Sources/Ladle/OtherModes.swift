import SoupKit
import SwiftUI

struct TVView: View {
    @EnvironmentObject var e: Engine
    var body: some View {
        ZStack {
            Theme.color(0)
            if let p = e.picture {
                Image(decorative: p, scale: 1).resizable().interpolation(.high).aspectRatio(4 / 3, contentMode: .fit)
                    .overlay(alignment: .topTrailing) { Text(e.videoNote).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.base).padding(.horizontal, 8).padding(.vertical, 4).background(Theme.text, in: .rect(cornerRadius: 5)).padding(12) }
            } else { channels }
        }
    }
    private var channels: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(e.settings.running ? e.videoNote : "Paused").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Pick the channel your camera is sending on.").font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            Grid(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(Channel.bands, id: \.0) { band, list in
                    GridRow {
                        Text(band).font(.system(size: 13)).foregroundStyle(Theme.muted).gridColumnAlignment(.leading).padding(.trailing, 14)
                        ForEach(list, id: \.self) { c in
                            let on = c.mhz == e.settings.tvMHz
                            Button { e.settings.tvMHz = c.mhz } label: {
                                Text(String(c.mhz)).font(.system(size: 13, weight: .medium).monospacedDigit()).foregroundStyle(on ? Theme.base : Theme.text)
                                    .frame(maxWidth: 82, minHeight: 32).background(on ? Theme.text : Theme.raised, in: .rect(cornerRadius: 6)).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("\(c.name), \(c.mhz) MHz").accessibilityAddTraits(on ? .isSelected : []).help(c.name)
                        }
                    }
                }
            }
        }.padding(28)
    }
}

struct DevicesView: View {
    @EnvironmentObject var e: Engine
    @AppStorage("hideIdentities") private var hidden = true
    @AppStorage("deviceOrder") private var order = "Signal"
    @Environment(\.accessibilityReduceMotion) private var still
    private var sorted: [Device] {
        e.devices.sorted {
            switch order {
            case "Name": return ($0.advert.name ?? "\u{FFFF}", $0.id) < ($1.advert.name ?? "\u{FFFF}", $1.id)
            case "Packets": return ($1.packets, $0.id) < ($0.packets, $1.id)
            default: let a = ($0.rssi / 4).rounded(), b = ($1.rssi / 4).rounded(); return a == b ? $0.id < $1.id : a > b   // 4 dB steps, so rows don't swap constantly
            }
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 20) {
                Picker("Sort by", selection: $order) { ForEach(["Signal", "Name", "Packets"], id: \.self) { Text($0) } }.fixedSize()
                Spacer()
                Toggle("Hide names and addresses", isOn: $hidden).toggleStyle(.switch).tint(Theme.control).controlSize(.small).accessibilityIdentifier("hide").help("Bluetooth addresses belong to people nearby. Hide them before recording the screen.")
            }.font(.system(size: 13)).padding(.horizontal, 20).padding(.vertical, 10).background(Theme.raised)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(sorted) { d in DeviceRow(device: d, hidden: hidden); Rectangle().fill(Theme.line.opacity(0.5)).frame(height: 1).padding(.leading, 20) }
                }.animation(still ? nil : .snappy(duration: 0.35), value: sorted.map(\.id))
            }
            .overlay { if e.devices.isEmpty { Text(e.settings.running ? "Listening for Bluetooth devices…" : "Paused").font(.system(size: 15)).foregroundStyle(Theme.muted) } }
        }.background(Theme.color(0)).accessibilityIdentifier("devices")
    }
}

private struct DeviceRow: View {
    let device: Device, hidden: Bool
    @AppStorage(Palette.key) private var palette = Palette.tomato
    private var name: String { guard let n = device.advert.name, !n.isEmpty else { return device.advert.maker.map { "\($0) device" } ?? "Unknown device" }; return hidden ? String(n.prefix(1)) + "•••••" : n }
    private var address: String { hidden ? "••:••:••:••:••:" + device.id.suffix(2) : device.id }
    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text).lineLimit(1)
                Text(device.advert.name == nil ? "No name sent" : device.advert.maker ?? "Unknown maker").font(.system(size: 12)).foregroundStyle(Theme.muted).lineLimit(1)
            }.frame(minWidth: 150, maxWidth: .infinity, alignment: .leading)
            Text(address).font(.system(size: 13, design: .monospaced)).foregroundStyle(Theme.muted).help(device.advert.isRandom ? "Random address: it can change over time" : "Fixed address")
            Canvas { [palette] c, s in _ = palette   // recent levels, one bar per packet
                for (k, v) in device.history.enumerated() {
                    let q = Float(max(0.06, min(1, (v + 55) / 60))), h = s.height * CGFloat(q)
                    c.fill(Path(CGRect(x: s.width - CGFloat(device.history.count - k) * 3, y: s.height - h, width: 2, height: h)), with: .color(Theme.color(0.35 + 0.65 * q)))
                }
            }.frame(width: 180, height: 28).accessibilityHidden(true)
            Text("\(Int(device.rssi.rounded())) dBFS".replacingOccurrences(of: "-", with: "−")).font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.text).frame(width: 76, alignment: .trailing)
            Text("\(device.packets) \(device.packets == 1 ? "packet" : "packets")").font(.system(size: 12)).foregroundStyle(Theme.muted).frame(width: 90, alignment: .trailing)
        }.monospacedDigit().padding(.horizontal, 20).frame(height: 54).accessibilityElement(children: .combine)
    }
}

struct NoBoard: View {
    @EnvironmentObject var e: Engine
    let install: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "cable.connector").font(.system(size: 40, weight: .light)).foregroundStyle(Theme.muted).padding(.bottom, 8)
            Text(e.problem == nil ? e.status : "Can’t use the board yet").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text)
            Text(e.problem ?? "It needs the Ladle, ESPsoup or ESP-SDR firmware. If Chrome is using the board, disconnect it there first.")
                .font(.system(size: 14)).foregroundStyle(Theme.muted).multilineTextAlignment(.center).frame(maxWidth: 420)
                .accessibilityIdentifier("noBoard")
            Button("Install firmware…", action: install).padding(.top, 8).accessibilityIdentifier("installFirmware")
        }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.color(0))
    }
}
