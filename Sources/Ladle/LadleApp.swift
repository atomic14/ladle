import SwiftUI
import SoupKit

@main struct LadleApp: App {
    @StateObject private var engine = Engine()
    @StateObject private var nets = Networks()
    @State private var typing = false
    init() { NSApplication.shared.setActivationPolicy(.regular) }
    private func tune(_ by: Int) { engine.settings.mode == .tv ? (engine.settings.tvMHz = Band.snap(engine.settings.tvMHz + by, from: engine.settings.tvMHz)) : (engine.settings.mhz = Band.snap(engine.settings.mhz + by, from: engine.settings.mhz)) }
    private var tunable: Bool { [.spectrum, .tv].contains(engine.settings.mode) }
    var body: some Scene {
        Window("Ladle", id: "main") { ContentView(typing: $typing).environmentObject(engine).environmentObject(nets).frame(minWidth: 1080, minHeight: 600).preferredColorScheme(.dark).tint(Theme.muted) }
            .defaultSize(width: 1280, height: 800)
            .windowToolbarStyle(.unified)
            .commands {
                CommandGroup(after: .toolbar) { ForEach(Array(Mode.allCases.enumerated()), id: \.element) { i, m in
                    Button(m.rawValue) { engine.settings.mode = m }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)"))) } }
                CommandMenu("Tune") {
                    Group {
                        Button("Enter Frequency…") { typing = true }.keyboardShortcut("l")
                        Divider()
                        Button("Up 1 MHz") { tune(1) }.keyboardShortcut(.rightArrow)
                        Button("Down 1 MHz") { tune(-1) }.keyboardShortcut(.leftArrow)
                        Button("Up 20 MHz") { tune(20) }.keyboardShortcut(.rightArrow, modifiers: [.command, .shift])
                        Button("Down 20 MHz") { tune(-20) }.keyboardShortcut(.leftArrow, modifiers: [.command, .shift])
                    }.disabled(!tunable)
                }
            }
    }
}

struct ContentView: View {
    @EnvironmentObject var e: Engine
    @EnvironmentObject var nets: Networks
    @AppStorage("showNetworks") private var showNetworks = false
    @AppStorage("showLabels") private var showLabels = true
    @AppStorage(Palette.key) private var palette = Palette.tomato
    @Binding var typing: Bool
    var body: some View {
        VStack(spacing: 0) {
            Tuner(typing: $typing)
            Group {
                if !e.connected { NoBoard() } else {
                    switch e.settings.mode {
                    case .spectrum, .panorama: ScopeView()
                    case .tv: TVView()
                    case .bluetooth: DevicesView()
                    case .wifi: ChannelsView()
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            StatusBar()
        }
        .background(Theme.base)
        .task(id: "\(e.settings.mode == .wifi || (e.settings.mode == .spectrum && showNetworks))") {
            guard e.settings.mode == .wifi || (e.settings.mode == .spectrum && showNetworks) else { return }
            while !Task.isCancelled { nets.scanIfOld(); try? await Task.sleep(for: .seconds(5)) }
        }
        .onChange(of: palette, initial: true) { Theme.palette = palette }
        .toolbar(removing: .title)
        .toolbarBackground(Theme.base, for: .windowToolbar).toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Mode", selection: $e.settings.mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).accessibilityIdentifier("mode")
            }
            ToolbarItem(placement: .principal) { Spacer() }
            ToolbarItemGroup(placement: .primaryAction) {
                if e.settings.mode == .spectrum {
                    Toggle(isOn: $showLabels) { SwiftUI.Label("Labels", systemImage: "tag") }.help("Say what signals look like").accessibilityIdentifier("labels")
                    Toggle(isOn: $showNetworks) { SwiftUI.Label("Networks", systemImage: "wifi") }.help("Show the Wi-Fi networks this Mac can see").accessibilityIdentifier("networks")
                    CaptureMenus()
                }
                if e.settings.mode == .tv { Picker("Standard", selection: $e.settings.standard) { Text("PAL or NTSC").tag(0); Text("PAL").tag(1); Text("NTSC").tag(2) }.pickerStyle(.menu) }
                if e.settings.mode != .tv { PaletteButton() }
                GainButton()
                Button { e.settings.running.toggle() } label: { Label(e.settings.running ? "Pause" : "Start", systemImage: e.settings.running ? "pause.fill" : "play.fill") }
                    .help(e.settings.running ? "Pause (Space)" : "Start (Space)").keyboardShortcut(.space, modifiers: []).disabled(typing).accessibilityIdentifier("run")
            }
        }
    }
}

struct CaptureMenus: View {
    @EnvironmentObject var e: Engine
    var body: some View {
        Picker("Capture", selection: Binding(get: { e.settings.gapFree }, set: { g in var s = e.settings; s.gapFree = g; if !s.rates.contains(s.rate) { s.rate = s.rates[0] }; e.settings = s })) {
            Text("Snapshots").tag(false); Text("Nearly gap-free").tag(true) }.pickerStyle(.menu).accessibilityIdentifier("capture").help("How the board captures")
        Picker("Width", selection: $e.settings.rate) { ForEach(e.settings.rates, id: \.self) { Text("\($0 / 1_000_000) MHz wide").tag($0) } }.pickerStyle(.menu).accessibilityIdentifier("width").help("How much spectrum to show")
        if let b = e.limits?.bandwidth, b.count >= 2 {
            Picker("Filter", selection: $e.settings.bandwidth) { Text("Widest filter").tag(0); ForEach([12, 20, 30, 40].filter { (b[0]...b[1]).contains($0) }, id: \.self) { Text("\($0) MHz filter").tag($0) } }
                .pickerStyle(.menu).accessibilityIdentifier("filter").help("Receive filter")
        }
    }
}

struct PaletteButton: View {
    @AppStorage(Palette.key) private var palette = Palette.tomato
    @State private var open = false
    var body: some View {
        Button { open.toggle() } label: { SwiftUI.Label("Colours", systemImage: "paintpalette") }
            .help("Signal colours").accessibilityIdentifier("palette")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Palette.allCases) { p in
                        Button { palette = p } label: {
                            HStack(spacing: 12) {
                                RoundedRectangle(cornerRadius: 4).fill(p.strip).frame(width: 110, height: 22)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(p.rawValue).font(.system(size: 13, weight: .medium)).foregroundStyle(Theme.text)
                                    if !p.note.isEmpty { Text(p.note).font(.system(size: 11)).foregroundStyle(Theme.muted) }
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.text).opacity(p == palette ? 1 : 0)
                            }.padding(.horizontal, 10).frame(height: 38).background(p == palette ? Theme.line : .clear, in: .rect(cornerRadius: 6)).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(p.rawValue).accessibilityAddTraits(p == palette ? .isSelected : [])
                    }
                }.padding(8).frame(width: 370).presentationBackground(Theme.raised)
            }
    }
}

struct GainButton: View {
    @EnvironmentObject var e: Engine
    @State private var open = false
    private var fixed: Bool { [.tv, .bluetooth, .wifi].contains(e.settings.mode) }
    var body: some View {
        Button { open.toggle() } label: { Text(!e.settings.autoGain ? "Gain \(e.settings.gain)" : fixed ? "Gain 60" : "Auto gain").monospacedDigit() }
            .accessibilityIdentifier("gain").help("Receiver gain")
            .popover(isPresented: $open, arrowEdge: .bottom) {
                let g = e.limits?.gain ?? [0, 80, 1]
                VStack(alignment: .leading, spacing: 12) {
                    Toggle("Automatic gain", isOn: $e.settings.autoGain).toggleStyle(.switch).tint(Theme.control)
                    if fixed && e.settings.autoGain { Text("This mode needs a steady gain, so automatic means 60.").font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                    HStack {
                        Slider(value: Binding(get: { Double(e.settings.gain) }, set: { e.settings.gain = Int($0) }), in: Double(g[0])...Double(max(g[1], g[0] + 1))) { Text("Gain") }.labelsHidden()
                        Text("\(e.settings.gain)").monospacedDigit().frame(width: 28, alignment: .trailing)
                    }.disabled(e.settings.autoGain)
                }.padding(16).frame(width: 260).presentationBackground(Theme.raised)
            }
    }
}

struct StatusBar: View {
    @EnvironmentObject var e: Engine
    var body: some View {
        HStack(spacing: 22) {
            if e.connected {
                Label(e.problem ?? (e.settings.running ? "Connected" : "Paused"), systemImage: e.problem != nil ? "exclamationmark.triangle.fill" : e.settings.running ? "checkmark.circle.fill" : "pause.circle.fill")
                    .foregroundStyle(e.problem != nil ? Theme.warning : Theme.text).lineLimit(1).accessibilityIdentifier("status")
                Text(e.firmware).lineLimit(1)
            } else { Text("Not connected").accessibilityIdentifier("status") }
            Spacer()
            if e.connected && e.settings.running {
                Text(e.rateText).foregroundStyle(Theme.text).accessibilityIdentifier("rate")
                if [.spectrum, .panorama].contains(e.settings.mode) { Text("Longest pause \(Int(e.worstGap * 1000)) ms").help("Longest time between updates in the last 10 seconds") }
                Text("\(e.retries) damaged").foregroundStyle(e.retries > 0 ? Theme.warning : Theme.muted).help("Transfers that failed their checksum or went missing")
            }
        }.monospacedDigit().font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted).padding(.horizontal, 20).frame(height: 32).background(Theme.base)
    }
}
