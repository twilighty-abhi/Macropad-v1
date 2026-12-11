// UI for the meeting bridge (spec §6): extension status, current call, reveal-folder helper.
import AppKit
import CutPadSystem
import SwiftUI

@MainActor
enum BridgeText {
    /// "Extension connected (Dia, Chrome)" / "Extension not connected" / listener error.
    static func status(_ b: MeetingBridge) -> String {
        if let e = b.lastError, !b.listening { return "Browser bridge: \(e)" }
        if b.clientCount == 0 { return "Browser extension not connected" }
        let names = b.browsers
        return "Extension connected" + (names.isEmpty ? "" : " in \(names.joined(separator: ", "))")
            + (b.clientCount > names.count && !names.isEmpty ? " (\(b.clientCount))" : "")
    }

    /// "Google Meet · mic muted · cam on"
    static func call(_ c: MeetingCall) -> String {
        var parts = [c.siteName]
        switch c.micOn { case true?: parts.append("mic on"); case false?: parts.append("mic muted"); case nil: parts.append("mic ?") }
        switch c.camOn { case true?: parts.append("cam on"); case false?: parts.append("cam off"); case nil: parts.append("cam ?") }
        if c.handUp == true { parts.append("hand up") }
        return parts.joined(separator: " · ")
    }

    /// Where the unpacked extension lives: the app bundle (copied by build_app.sh), then the
    /// source tree (dev builds), then CUTPAD_EXTENSION_DIR.
    static func extensionFolder() -> URL? {
        var c: [URL] = []
        if let p = ProcessInfo.processInfo.environment["CUTPAD_EXTENSION_DIR"] { c.append(URL(fileURLWithPath: p)) }
        if let r = Bundle.main.resourceURL { c.append(r.appendingPathComponent("extension")) }
        #if DEBUG   // running from source: Sources/CutPad/BridgeViews.swift -> repo/extension (no source paths in release builds)
        c.append(URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("extension"))
        #endif
        var isDir: ObjCBool = false
        return c.first { FileManager.default.fileExists(atPath: $0.path, isDirectory: &isDir) && isDir.boolValue }
    }
}

/// "Browser extension" section for the Device pane and Settings.
struct BrowserExtensionSection: View {
    @EnvironmentObject var bridge: MeetingBridge
    @State private var folder = BridgeText.extensionFolder()

    var body: some View {
        Section {
            LabeledContent("Status") {
                HStack {
                    StatusDot(color: bridge.clientCount > 0 ? .green : (bridge.listening ? .gray : .red))
                    Text(BridgeText.status(bridge)).multilineTextAlignment(.trailing)
                }
            }
            LabeledContent("Call", value: bridge.activeCall.map(BridgeText.call) ?? "None")
            if let c = bridge.activeCall, !c.title.isEmpty {
                LabeledContent("Meeting", value: "\(c.title) (\(c.browser))")
            }
            LabeledContent("Listening on", value: bridge.listening ? "ws://127.0.0.1:\(bridge.port)/bridge" : "—")
            HStack {
                Button("Reveal Extension Folder") {
                    folder = BridgeText.extensionFolder()
                    if let folder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
                }
                .disabled(folder == nil)
                if folder == nil {
                    Text("Extension folder not found in this build.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
        } header: {
            Text("Browser extension")
        } footer: {
            Text("Needed for in-call mute sync: it tells CutPad when you mute in Google Meet or Zoom (their button or ⌘D) and lets the pad press Mic, Camera, Hand and Leave even in a background tab. Install: open dia://extensions or chrome://extensions, turn on Developer mode, click “Load unpacked” and choose the revealed folder. Without it CutPad guesses meetings from mic/camera use and mutes the system mic.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear { folder = BridgeText.extensionFolder() }
    }
}

/// Device → app profile sync status + Import / Send buttons (§7), for the Device pane.
struct DeviceProfilesRows: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        switch model.deviceProfiles {
        case .differs(let dev):
            VStack(alignment: .leading, spacing: 6) {
                Label("The pad has different profiles", systemImage: "arrow.left.arrow.right.circle.fill")
                    .foregroundStyle(.orange)
                let onPad = dev.padDoc.profiles
                Text("The pad has \(onPad.count) profiles (\(onPad.map(\.name).prefix(8).joined(separator: ", "))), probably changed on another Mac. “Import from Pad” replaces the ones that are on here (profiles turned off on this Mac are kept; a backup is kept next to profiles.json); “Send to Pad” replaces the pad's.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Import from Pad") { model.importDeviceProfiles() }
                    Button("Send to Pad") { model.sendProfilesToDevice() }
                }
            }
        case .unreadable(let e):
            Label(e, systemImage: "xmark.octagon.fill").foregroundStyle(.red).textSelection(.enabled)
        case .same, .unknown:
            EmptyView()
        }
        if let n = model.lastImportNote {
            Text(n).font(.caption).foregroundStyle(.secondary)
        }
    }
}
