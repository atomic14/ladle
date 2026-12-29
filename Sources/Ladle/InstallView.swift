import AppKit
import SoupKit
import SwiftUI

/// Puts firmware on connected boards.
struct InstallView: View {
    @ObservedObject var first: Engine
    @ObservedObject var second: Engine
    let boards: Int
    @Environment(\.dismiss) private var dismiss
    @State private var firmware: Firmware?
    @State private var problem: String?
    @State private var looking = false
    private var busy: Bool { first.installing != nil || second.installing != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Install firmware").font(.system(size: 20, weight: .semibold)).foregroundStyle(Theme.text)
                Text("Puts the Ladle firmware on an ESP32-C5 board. It replaces whatever is on the board now.").foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                if looking { ProgressView().controlSize(.small); Text("Looking for the newest release…").foregroundStyle(Theme.muted) }
                else if let f = firmware { Text("Version \(f.version)").foregroundStyle(Theme.text).accessibilityIdentifier("available") }
                else { Text(problem ?? "").foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true).accessibilityIdentifier("installProblem") }
                Spacer()
                Button("Newest release") { find() }.disabled(looking || busy)
                Button("From a folder…") { choose() }.disabled(looking || busy).help("Use a build from tools/build_firmware.py").accessibilityIdentifier("folder")
            }
            VStack(spacing: 1) {
                if boards == 0 { Text("Plug in a board to continue.").foregroundStyle(Theme.muted).frame(maxWidth: .infinity, alignment: .leading).padding(14).background(Theme.raised) }
                if boards > 0 { row(first, boards > 1 ? "First board" : "Board") }
                if boards > 1 { row(second, "Second board") }
            }.clipShape(.rect(cornerRadius: 8))
            HStack { Text(busy ? "Keep the board plugged in." : "").foregroundStyle(Theme.muted); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).disabled(busy) }
        }
        .font(.system(size: 13)).padding(24).frame(width: 560).background(Theme.base).interactiveDismissDisabled(busy)
        .onAppear { first.installNote = nil; second.installNote = nil; if firmware == nil { find() } }
    }
    private func row(_ e: Engine, _ name: String) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.text)
                Text(e.installNote ?? (e.connected ? e.firmware : "Not in use by Ladle")).foregroundStyle(e.installFailed ? Theme.warning : Theme.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if let p = e.installing { ProgressView(value: p).frame(width: 150).tint(Theme.control); Text("\(Int(p * 100))%").monospacedDigit().foregroundStyle(Theme.text).frame(width: 38, alignment: .trailing) }
            else { Button("Install") { if let firmware { e.install(firmware) } }.disabled(firmware == nil || busy).accessibilityIdentifier(e.slot == 0 ? "installFirst" : "installSecond") }
        }.padding(14).background(Theme.raised)
    }
    private func load(_ get: @escaping @Sendable () async throws -> Firmware) {
        looking = true; problem = nil; firmware = nil
        Task { do { firmware = try await get() } catch { problem = error.localizedDescription }; looking = false }
    }
    private func find() { load { try await Firmware.latest() } }
    private func choose() {
        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.message = "Choose a firmware build: the folder with manifest.json"
        if p.runModal() == .OK, let u = p.url { load { try await Firmware(folder: u) } }
    }
}
