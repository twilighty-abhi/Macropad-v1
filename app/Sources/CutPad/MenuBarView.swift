import AppKit
import CutPadSystem
import SwiftUI

/// Observes only the connection flag: redrawing the status item is the most expensive
/// thing this app can do, so nothing else may invalidate it.
struct MenuBarLabel: View {
    @ObservedObject var badge: LinkBadge

    var body: some View {
        Image(systemName: badge.connected ? "dial.medium.fill" : "dial.medium")
            .accessibilityLabel(badge.connected ? "CutPad connected" : "CutPad not connected")
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var link: DeviceLink
    @EnvironmentObject var meeting: MeetingMonitor
    @EnvironmentObject var bridge: MeetingBridge

    var body: some View {
        // Pad status + what it shows.
        Text(statusLine)
        if link.connected, let p = currentProfile {
            Label { Text(profileLine(p)) } icon: { Image(nsImage: SetupSwatch.image(p.color, size: 12)) }
        }
        Text(model.syncStatus.title)
        syncAction

        Menu("Switch Profile") {
            Picker("Profile", selection: Binding(get: { link.currentProfileId ?? "" },
                                                 set: { if !$0.isEmpty { link.selectProfile($0) } })) {
                ForEach(store.doc.profiles.filter(\.enabled)) { p in
                    Label { Text(p.name) } icon: { Image(nsImage: SetupSwatch.image(p.color, size: 12)) }.tag(p.id)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        }
        .disabled(!link.connected)

        Menu("Screensaver") {
            // Edits the settings like the Screen pane, so the change autosaves and syncs to the pad.
            Picker("Screensaver", selection: $store.doc.settings.screenSaver) {
                ForEach(Settings.screenSavers, id: \.self) { Text(ScreenSettingsSection.saverNames[$0] ?? $0).tag($0) }
                if !Settings.screenSavers.contains(store.doc.settings.screenSaver) {
                    Text("Unknown “\(store.doc.settings.screenSaver)”").tag(store.doc.settings.screenSaver)
                }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Preview on Pad") { link.previewSaver(store.doc.settings.screenSaver) }
                .disabled(!link.connected || store.doc.settings.screenSaver == "off"
                          || !Settings.screenSavers.contains(store.doc.settings.screenSaver))
            Button("Sleep Pad Screen Now") { link.sleepPadScreen() }
                .disabled(!link.connected || link.padAsleep)
            Divider()
            Button("Screen Settings…") { showScreenSettings() }
        }

        // Meeting controls (only during a call the extension reports).
        if let call = bridge.activeCall {
            Divider()
            Text(BridgeText.call(call))
            Button {
                model.runHost("mic_toggle")
            } label: {
                Label(meeting.effectiveMicMuted ? "Unmute Mic" : "Mute Mic",
                      systemImage: meeting.effectiveMicMuted ? "mic.slash.fill" : "mic")
            }
            Button {
                model.runHost("meeting_cam")
            } label: {
                Label(call.camOn == true ? "Turn Camera Off" : "Turn Camera On",
                      systemImage: call.camOn == true ? "video" : "video.slash")
            }
            Button {
                model.runHost("meeting_leave")
            } label: {
                Label("Leave Call", systemImage: "phone.down")
            }
        } else if meeting.inMeeting, let pid = meeting.meetingProfileId {
            Divider()
            Text("In a meeting · \(meeting.meetingHost ?? store.profile(id: pid)?.name ?? pid)")
            Button {
                model.runHost("mic_toggle")
            } label: {
                Label(meeting.effectiveMicMuted ? "Unmute Mic" : "Mute Mic",
                      systemImage: meeting.effectiveMicMuted ? "mic.slash.fill" : "mic")
            }
        }

        Divider()

        Button("Edit Current Profile…") { editCurrent() }
            .keyboardShortcut("e")
        Button("Open CutPad…") {
            WindowTracker.shared.showMainWindow(model)
            NSApp.activate(ignoringOtherApps: true)
        }
        .keyboardShortcut("o")

        Divider()

        Button("Setup…") { WindowTracker.shared.showSetup(model) }
        Button("Settings…") { WindowTracker.shared.showSettings(model) }
            .keyboardShortcut(",")

        Divider()
        Button("Quit CutPad") { AppDelegate.quitRequested = true; NSApp.terminate(nil) }
            .keyboardShortcut("q")
    }

    private var currentProfile: Profile? { link.currentProfileId.flatMap { store.profile(id: $0) } }

    private func profileLine(_ p: Profile) -> String {
        "Showing \(p.name)" + (link.pinnedId == p.id ? " (meeting)" : "")
    }

    @ViewBuilder private var syncAction: some View {
        switch model.syncStatus {
        case .blocked: Button("Show Problems…") { model.showFirstProblem() }
        case .conflict:
            Button("Use the Pad's Profiles") { model.importDeviceProfiles() }
            Button("Send This Mac's Profiles to the Pad") { model.sendProfilesToDevice() }
        case .notSynced, .failed: Button("Apply Changes to Pad") { model.syncNow() }.disabled(!model.canSync)
        default: EmptyView()
        }
    }

    private var statusLine: String {
        if link.connected { return "CutPad connected" }
        if link.portOpen { return "CutPad: waiting for the pad…" }
        return "Pad not connected"
    }

    /// Main window on the Screen & Screensaver settings page.
    private func showScreenSettings() {
        WindowTracker.shared.showSettings(model, page: .screen)
    }

    /// Editor on the profile the pad shows (or the first profile if the pad isn't connected).
    private func editCurrent() {
        if let id = link.currentProfileId ?? store.doc.profiles.first?.id {
            EditorNav.shared.request = .init(profileID: id, slot: nil)
        }
        WindowTracker.shared.showMainWindow(model)
        NSApp.activate(ignoringOtherApps: true)
    }
}
