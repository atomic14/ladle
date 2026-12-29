import SwiftUI
import SoupKit

@main struct LadleApp: App {
    @StateObject private var first = Engine()
    @StateObject private var second = Engine(slot: 1)
    @StateObject private var nets = Networks()
    @State private var typing = false
    @State private var installing = false
    @State private var controlsSecond = false
    @AppStorage("useBoth") private var both = false
    /// The board the controls and menus act on.
    private var engine: Engine { both && controlsSecond && first.settings.mode == .spectrum ? second : first }
    init() { NSApplication.shared.setActivationPolicy(.regular) }
    private func tune(_ by: Int) { engine.settings.mode == .tv ? (engine.settings.tvMHz = Band.snap(engine.settings.tvMHz + by, from: engine.settings.tvMHz)) : (engine.settings.mhz = Band.snap(engine.settings.mhz + by, from: engine.settings.mhz)) }
    private var tunable: Bool { [.spectrum, .tv].contains(engine.settings.mode) }
    var body: some Scene {
        Window("Ladle", id: "main") { ContentView(first: first, second: second, typing: $typing, controlsSecond: $controlsSecond, installing: $installing).environmentObject(engine).environmentObject(nets).frame(minWidth: 1080, minHeight: 600).preferredColorScheme(.dark).tint(Theme.muted) }
            .defaultSize(width: 1280, height: 800)
            .windowToolbarStyle(.unified)
            .commands {
                CommandGroup(after: .toolbar) { ForEach(Array(Mode.allCases.enumerated()), id: \.element) { i, m in
                    Button(m.rawValue) { first.settings.mode = m }.keyboardShortcut(KeyEquivalent(Character("\(i + 1)"))) } }
                CommandMenu("Board") { Button("Install Firmware…") { installing = true } }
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
    /// The board being controlled: `first`, unless the second one's half of Spectrum is selected.
    @EnvironmentObject var e: Engine
    @ObservedObject var first: Engine
    @ObservedObject var second: Engine
    @AppStorage("useBoth") private var both = false
    @AppStorage("myNetwork") private var mine = ""
    @AppStorage("myChannel") private var myChannel = 0
    @State private var boards = 0
    private var split: Bool { both && first.settings.mode == .spectrum }
    private var other: Engine? { split ? (e === first ? second : first) : nil }
    /// Two boards share the work in Spectrum and Wi-Fi only.
    private func share() {
        let m = first.settings.mode
        if [.spectrum, .wifi].contains(m), second.settings.mode != m { second.settings.mode = m }
        if second.settings.running != first.settings.running { second.settings.running = first.settings.running }
        second.enabled = both && [.spectrum, .wifi].contains(m)
        first.helped = both && m == .wifi && second.connected && second.decodes
        let p = mine.isEmpty ? nil : (name: mine, channel: myChannel); first.pick = p; second.pick = p
    }
    @EnvironmentObject var nets: Networks
    @AppStorage("showNetworks") private var showNetworks = false
    @AppStorage("showLabels") private var showLabels = true
    @AppStorage(Palette.key) private var palette = Palette.tomato
    @Binding var typing: Bool
    @Binding var controlsSecond: Bool
    @Binding var installing: Bool
    var body: some View {
        VStack(spacing: 0) {
            Tuner(typing: $typing, other: other)
            Group {
                if split {
                    HStack(spacing: 2) {
                        Pane(e: first, selected: e === first) { typing = false; controlsSecond = false }
                        Pane(e: second, selected: e === second) { typing = false; controlsSecond = true }
                    }
                } else if !e.connected { NoBoard { installing = true } } else {
                    switch e.settings.mode {
                    case .spectrum, .panorama: ScopeView()
                    case .tv: TVView()
                    case .bluetooth: DevicesView()
                    case .wifi: ChannelsView(decoder: both && second.connected && second.decodes ? second : first)
                    }
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            StatusBar(other: both && [.spectrum, .wifi].contains(first.settings.mode) ? (e === first ? second : first) : nil)
        }
        .onChange(of: [first.settings.mode.rawValue, "\(first.settings.running) \(both) \(second.connected) \(second.decodes) \(myChannel)", mine], initial: true) { share() }
        .task { while !Task.isCancelled { boards = SerialPort.boards().count; try? await Task.sleep(for: .seconds(2)) } }
        .background(Theme.base)
        .task(id: "\(e.settings.mode == .wifi || (e.settings.mode == .spectrum && showNetworks))") {
            guard e.settings.mode == .wifi || (e.settings.mode == .spectrum && showNetworks) else { return }
            while !Task.isCancelled { nets.scanIfOld(); try? await Task.sleep(for: .seconds(5)) }
        }
        .onChange(of: palette, initial: true) { Theme.palette = palette }
        .sheet(isPresented: $installing) { InstallView(first: first, second: second, boards: boards) }
        .toolbar(removing: .title)
        .toolbarBackground(Theme.base, for: .windowToolbar).toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Mode", selection: $first.settings.mode) { ForEach(Mode.allCases) { Text($0.rawValue).tag($0) } }.pickerStyle(.segmented).accessibilityIdentifier("mode")
            }
            ToolbarItem(placement: .principal) { Spacer() }
            ToolbarItemGroup(placement: .primaryAction) {
                if boards > 1 || both, [.spectrum, .wifi].contains(first.settings.mode) {
                    Toggle(isOn: $both) { SwiftUI.Label("Both boards", systemImage: "rectangle.split.2x1") }.accessibilityIdentifier("both")
                        .help(first.settings.mode == .wifi ? "Measure with one board and decode packets with the other" : "Show two boards side by side")
                }
                if e.settings.mode == .spectrum {
                    Toggle(isOn: $showLabels) { SwiftUI.Label("Labels", systemImage: "tag") }.help("Say what signals look like").accessibilityIdentifier("labels")
                    Toggle(isOn: $showNetworks) { SwiftUI.Label("Networks", systemImage: "wifi") }.help("Show the Wi-Fi networks this Mac can see").accessibilityIdentifier("networks")
                    CaptureMenus()
                }
                if e.settings.mode == .tv { Picker("Standard", selection: $e.settings.standard) { Text("PAL or NTSC").tag(0); Text("PAL").tag(1); Text("NTSC").tag(2) }.pickerStyle(.menu) }
                if e.settings.mode != .tv { PaletteButton() }
                GainButton()
                Button { first.settings.running.toggle() } label: { Label(e.settings.running ? "Pause" : "Start", systemImage: e.settings.running ? "pause.fill" : "play.fill") }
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
    /// The other board, when both are in use.
    var other: Engine?
    private var damaged: Int { e.retries + (other?.retries ?? 0) }
    private var trouble: String? { e.problem ?? other?.problem }
    private var state: String { !e.settings.running ? "Paused" : other?.connected == true ? "2 boards connected" : "Connected" }
    var body: some View {
        HStack(spacing: 22) {
            if e.connected {
                Label(trouble ?? state, systemImage: trouble != nil ? "exclamationmark.triangle.fill" : e.settings.running ? "checkmark.circle.fill" : "pause.circle.fill")
                    .foregroundStyle(trouble != nil ? Theme.warning : Theme.text).lineLimit(1).accessibilityIdentifier("status")
                Text(e.firmware).lineLimit(1)
            } else { Text("Not connected").accessibilityIdentifier("status") }
            Spacer()
            if e.connected && e.settings.running {
                Text([e.rateText, other?.connected == true ? other!.rateText : ""].filter { !$0.isEmpty }.joined(separator: " + ")).foregroundStyle(Theme.text).accessibilityIdentifier("rate")
                if [.spectrum, .panorama].contains(e.settings.mode) { Text("Longest pause \(Int(e.worstGap * 1000)) ms").help("Longest time between updates in the last 10 seconds") }
                Text("\(damaged) damaged").foregroundStyle(damaged > 0 ? Theme.warning : Theme.muted).help("Transfers that failed their checksum or went missing")
            }
        }.monospacedDigit().font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.muted).padding(.horizontal, 20).frame(height: 32).background(Theme.base)
    }
}
