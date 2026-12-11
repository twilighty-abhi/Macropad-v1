// The Setup window: a live checklist with one-click fixes. Shown once on first launch and
// from the menu bar's "Setup…". Pad, sync and extension rows observe the app's existing
// published state; the permission rows come from SetupChecks, which only exists while this
// window is open.
import AppKit
import CutPadSystem
import ServiceManagement
import SwiftUI

enum Onboarding {
    static let shownKey = "setup.shownOnFirstLaunch"

    /// First launch: show Setup once.
    @MainActor static func showIfFirstLaunch(_ model: AppModel, defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: shownKey) else { return }
        defaults.set(true, forKey: shownKey)
        WindowTracker.shared.showSetup(model)
    }
}

struct OnboardingView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var link: DeviceLink
    @EnvironmentObject var bridge: MeetingBridge
    @StateObject private var checks: SetupChecks
    /// Rendering/tests: skip the live permission checks.
    var startChecks = true
    var onDone: () -> Void = {}

    init(checks: SetupChecks? = nil, startChecks: Bool = true, onDone: @escaping () -> Void = {}) {
        _checks = StateObject(wrappedValue: checks ?? SetupChecks())
        self.startChecks = startChecks
        self.onDone = onDone
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    padRow
                    Divider().padding(.leading, 52)
                    syncRow
                    Divider().padding(.leading, 52)
                    extensionRow
                    Divider().padding(.leading, 52)
                    automationRow
                    Divider().padding(.leading, 52)
                    screenRow
                    Divider().padding(.leading, 52)
                    loginRow
                }
                .padding(.vertical, 4)
            }
            Divider()
            footer
        }
        .frame(width: 600)
        .frame(minHeight: 560)
        .onAppear { if startChecks { checks.start() } }
        .onDisappear { checks.stop() }
    }

    // MARK: Header / footer

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "dial.medium.fill")
                .font(.system(size: 34))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 2) {
                Text("Set up CutPad").font(.title2.bold())
                Text(summary).foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(20)
    }

    private var footer: some View {
        HStack {
            if let e = checks.lastActionError {
                Label(e, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.callout).lineLimit(2)
            }
            Spacer()
            Button("Check Again") { checks.refresh(); link.connectIfNeeded(); model.refreshSync() }
            Button("Done") { onDone() }.keyboardShortcut(.defaultAction)
        }
        .padding(14)
    }

    private var states: [SetupRowState] {
        [padState, syncState, extensionState, automationState, screenState, loginState]
    }

    private var summary: String {
        let n = states.filter { $0 == .warning }.count
        return n == 0 ? "Everything is ready." : "\(n) thing\(n == 1 ? "" : "s") to look at. Each has a button that fixes it."
    }

    // MARK: Rows

    private var padState: SetupRowState { link.connected ? .ok : .warning }
    private var padRow: some View {
        SetupRow(state: padState, title: "Pad connected", detail: {
            if link.connected {
                return "CutPad is plugged in and answering" + (link.firmwareVersion.map { " (firmware \($0))." } ?? ".")
            }
            if link.portOpen { return "The pad's port is open but it isn't answering. Reloading the pad usually fixes this." }
            return "Plug the pad into a USB port with a data cable (charge-only cables don't work)."
        }()) {
            if !link.connected {
                if link.portOpen {
                    Button("Reload Pad") { link.reload() }
                } else {
                    Button("Try Again") { link.connectIfNeeded() }
                }
            }
        }
    }

    private var syncState: SetupRowState {
        switch model.syncStatus.level {
        case .ok: return .ok
        case .busy, .waiting: return .info
        case .warning, .error: return .warning
        }
    }
    private var syncRow: some View {
        SetupRow(state: syncState, title: "Profiles on the pad", detail: syncDetail) {
            switch model.syncStatus {
            case .blocked: Button("Show Problems") { model.showFirstProblem() }
            case .conflict:
                Button("Use Pad's") { model.importDeviceProfiles() }
                Button("Use Mac's") { model.sendProfilesToDevice() }
            case .notSynced, .failed: Button("Sync Now") { model.syncNow() }.disabled(!model.canSync)
            default: EmptyView()
            }
            if !model.autoSync {
                Button("Turn On Auto-Sync") { model.autoSync = true }
            }
        }
    }
    private var syncDetail: String {
        let s = model.syncStatus
        switch s {
        case .synced:
            return "Synced to pad." + (model.autoSync ? " Changes you make are sent to the pad automatically." : "")
        case .conflict:
            return "The pad has different profiles from this Mac. Pick which copy to keep (the other is backed up or overwritten)."
        case .blocked:
            return s.title + ". A profile has a mistake that would break the pad, so nothing is sent until it's fixed."
        default:
            return s.title + "."
        }
    }

    private var extensionState: SetupRowState { bridge.clientCount > 0 ? .ok : .warning }
    private var extensionRow: some View {
        SetupRow(state: extensionState, title: "Browser extension", detail: extensionDetail) {
            Button("Show Extension Folder") {
                if let f = BridgeText.extensionFolder() { NSWorkspace.shared.activateFileViewerSelecting([f]) }
            }
            .disabled(BridgeText.extensionFolder() == nil)
            if checks.diaInstalled {
                if checks.diaProfiles.count > 1 {
                    Menu("Open Dia Extensions Page") {
                        ForEach(checks.diaProfiles, id: \.self) { p in
                            Button(p) { checks.openDiaExtensions(profile: p) }
                        }
                    }
                    .fixedSize()
                } else {
                    Button("Open Dia Extensions Page") {
                        if let p = checks.diaProfiles.first { checks.openDiaExtensions(profile: p) }
                    }
                    .disabled(checks.diaProfiles.isEmpty)
                    .help(checks.diaProfiles.isEmpty ? "Allow CutPad to control Dia (below) and open a Dia window first." : "")
                }
            }
        }
    }
    private var extensionDetail: String {
        if bridge.clientCount > 0 {
            let parts = bridge.browsers.map { b -> String in
                let n = bridge.clients.filter { $0.browser == b }.count
                return n > 1 ? "\(b) (\(n) profiles)" : b
            }
            return "Connected in \(parts.isEmpty ? "a browser" : parts.joined(separator: ", ")). The pad can mute, turn the camera on or off and leave Meet and Zoom calls, even in a background tab."
        }
        if !bridge.listening, let e = bridge.lastError { return "CutPad can't listen for the extension: \(e)" }
        return "Not connected. Add it to each browser profile you take calls in: open the extensions page, turn on Developer mode, click “Load unpacked” and choose the extension folder."
    }

    private var automationState: SetupRowState {
        switch checks.automation {
        case .granted, .notInstalled: return .ok
        case .checking, .notRunning: return .info
        case .notDetermined, .denied, .failed: return .warning
        }
    }
    private var automationRow: some View {
        SetupRow(state: automationState, title: "Allow CutPad to control Dia", detail: {
            switch checks.automation {
            case .checking: return "Checking…"
            case .notInstalled: return "Dia isn't installed, so this isn't needed."
            case .notRunning: return "Open Dia to check this. CutPad uses it to find meeting tabs and to open the extensions page."
            case .granted: return "Allowed. CutPad can find meeting tabs in Dia and open its extensions page."
            case .notDetermined: return "Not allowed yet. Click Allow and confirm in the macOS dialog."
            case .denied: return "Turned off. Switch on Dia under CutPad in System Settings › Privacy & Security › Automation."
            case .failed(let e): return "Couldn't check: \(e)"
            }
        }()) {
            switch checks.automation {
            case .notDetermined: Button("Allow…") { checks.checkAutomation(prompt: true) }
            case .denied, .failed: Button("Open System Settings") { checks.openAutomationSettings() }
            case .notRunning:
                Button("Open Dia") {
                    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: SetupChecks.diaBundleID) {
                        NSWorkspace.shared.openApplication(at: u, configuration: .init()) { _, _ in }
                    }
                }
            default: EmptyView()
            }
        }
    }

    private var screenState: SetupRowState { checks.screenRecording ? .ok : .warning }
    private var screenRow: some View {
        SetupRow(state: screenState, title: "Screen Recording",
                 detail: checks.screenRecording
                    ? "Allowed. Screenshot keys (like SHOT) can capture just the meeting window."
                    : "Needed only for screenshot keys that capture a single window. macOS asks once; after that it's a switch in System Settings.") {
            if !checks.screenRecording {
                Button("Allow…") { checks.requestScreenRecording() }
            }
        }
    }

    private var loginState: SetupRowState {
        switch checks.loginItem {
        case .enabled: return .ok
        case .requiresApproval: return .warning
        default: return .info
        }
    }
    private var loginRow: some View {
        SetupRow(state: loginState, title: "Open at login", detail: {
            switch checks.loginItem {
            case .enabled: return "CutPad starts when you log in, so the pad always follows the app you're in."
            case .requiresApproval: return "Waiting for approval in System Settings › General › Login Items."
            default: return "Off. Without CutPad running, the pad still works but can't switch profiles by app or run Mac actions."
            }
        }()) {
            Toggle("", isOn: Binding(get: { checks.loginItem == .enabled || checks.loginItem == .requiresApproval },
                                     set: { checks.setLaunchAtLogin($0) }))
                .toggleStyle(.switch).labelsHidden()
            if checks.loginItem == .requiresApproval {
                Button("Open Login Items") { checks.openLoginItemsSettings() }
            }
        }
    }
}

enum SetupRowState { case ok, warning, info }

struct SetupRow<Actions: View>: View {
    let state: SetupRowState
    let title: String
    let detail: String
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon.frame(width: 24).padding(.top, 1)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) { actions() }.controlSize(.regular)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case .ok: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).font(.title2)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).font(.title2)
        case .info: Image(systemName: "circle.dotted").foregroundStyle(.secondary).font(.title2)
        }
    }
}
