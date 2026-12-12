import AppKit
import CutPadSystem
import SwiftUI

struct MainWindow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var link: DeviceLink
    @Environment(\.undoManager) private var undoManager
    @StateObject private var editor = EditorModel()
    @ObservedObject private var nav = EditorNav.shared
    @AppStorage("editorShowLibrary") private var showLibrary = true
    @AppStorage("pressToSelect") private var pressToSelect = true

    var body: some View {
        NavigationSplitView {
            EditorSidebar(editor: editor)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } detail: {
            detail
                .inspector(isPresented: libraryShown) {
                    ActionLibraryView()
                        .libraryApply(key: keyTarget == nil ? nil : { editor.apply(keyPreset: $0) },
                                      knob: { editor.apply(knobPreset: $0) },
                                      template: { editor.apply(template: $0) },
                                      target: keyTarget ?? (editor.slot == .knob ? "Knob" : nil))
                        .inspectorColumnWidth(min: 240, ideal: 290, max: 420)
                }
        }
        .frame(minWidth: 880, minHeight: 600)
        .navigationTitle(title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .sheet(isPresented: $editor.showNewProfile) {
            NewProfileSheet(editor: editor)
        }
        .onAppear {
            editor.attach(store: store, undo: undoManager)
            if editor.sidebar == nil { editor.sidebar = store.doc.profiles.first.map { .profile($0.uid) } ?? .device }
            handleNav(nav.request)
        }
        .onChange(of: undoManager) { _, u in editor.attach(store: store, undo: u) }
        .onChange(of: nav.request) { _, r in handleNav(r) }
        .onChange(of: store.doc.profiles.map(\.uid)) { _, _ in editor.fixSelection() }
        .onReceive(link.events.receive(on: RunLoop.main)) { ev in
            guard pressToSelect, editor.selectedUID != nil else { return }
            switch ev {
            case .key(let n, down: true): editor.slot = .key(n)
            case .knobPress(down: true): editor.slot = .knob
            default: break
            }
        }
        .alert("CutPad", isPresented: Binding(get: { editor.alert != nil }, set: { if !$0 { editor.alert = nil } })) {
            Button("OK") { editor.alert = nil }
        } message: { Text(editor.alert ?? "") }
        .alert("Couldn't load profiles", isPresented: Binding(get: { store.lastError != nil && !(store.lastError ?? "").hasPrefix("Save") },
                                                             set: { if !$0 { store.lastError = nil } })) {
            Button("OK") { store.lastError = nil }
        } message: { Text(store.lastError ?? "") }
    }

    @ViewBuilder private var detail: some View {
        switch editor.sidebar {
        case .profile(let uid):
            ProfileEditor(uid: uid, editor: editor)
        case .settings(let page):
            SettingsPageView(page: page)
        case .device, nil:
            DevicePane()
        }
    }

    /// "Key B3" when a key is selected (what the library's "+" will change).
    private var keyTarget: String? {
        if case .key(let i) = editor.slot { return "Key B\(i + 1)" }
        return nil
    }

    private var libraryShown: Binding<Bool> {
        Binding(get: { showLibrary && editor.selectedUID != nil }, set: { showLibrary = $0 })
    }

    private var title: String {
        guard let p = editor.selectedProfile else { return "CutPad" }
        return p.name.isEmpty ? p.id : p.name
    }

    private var subtitle: String {
        guard let p = editor.selectedProfile else { return link.connected ? "Pad connected" : "Pad not connected" }
        return p.apps.isEmpty ? "Any app" : p.apps.map(AppInfo.name(for:)).joined(separator: ", ")
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { editor.showNewProfile = true } label: { Label("New Profile", systemImage: "plus") }
                .help("New profile…")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            SyncPill(model: model, sync: model.sync, store: model.store)
            Toggle(isOn: $pressToSelect) {
                Label("Select by pressing on pad", systemImage: "hand.point.up.left")
            }
            .toggleStyle(.button)
            .help(pressToSelect ? "On: pressing a key or the knob on the pad selects it here" : "Off: pressing keys on the pad doesn't change the selection")
            Menu {
                Button("Import Profiles…") { _ = EditorTransfer.importFile(editor: editor) }
                Divider()
                if let p = editor.selectedProfile {
                    Button("Export “\(p.name.isEmpty ? p.id : p.name)”…") {
                        EditorTransfer.export(store: store, uids: [p.uid], suggestedName: p.name.isEmpty ? p.id : p.name)
                    }
                }
                Button("Export All Profiles…") {
                    EditorTransfer.export(store: store, uids: store.doc.profiles.map(\.uid), suggestedName: "cutpad-profiles")
                }
            } label: {
                Label("Import / Export", systemImage: "square.and.arrow.up.on.square")
            }
            .help("Import or export .cutpad profile files")
            Button { editor.sidebar = .settings(.general) } label: { Label("Settings", systemImage: "gearshape") }
                .help("Settings (⌘,): general, meetings, pad, screen & screensaver, device")
            Button { showLibrary.toggle() } label: { Label("Library", systemImage: "sidebar.right") }
                .help("Show or hide the action library")
                .disabled(editor.selectedUID == nil)
        }
    }

    private func handleNav(_ r: EditorNav.Request?) {
        guard let r else { return }
        if let page = r.settings {
            editor.sidebar = .settings(page)
        } else if let p = store.doc.profiles.first(where: { $0.id == r.profileID }) {
            editor.sidebar = .profile(p.uid)
            if let s = r.slot { editor.slot = s }
        }
        DispatchQueue.main.async { EditorNav.shared.request = nil }
    }
}

/// Toolbar: "Apply to Pad" while changes wait (auto-sync is off by default), else a status pill.
/// Takes its objects explicitly: toolbar items are hosted outside the window's view tree
/// (and inside an NSMenu when the toolbar overflows), where environment objects can be
/// missing; reading a missing @EnvironmentObject crashes the app.
struct SyncPill: View {
    @ObservedObject var model: AppModel
    @ObservedObject var sync: DeviceSync
    @ObservedObject var store: ProfileStore

    var body: some View {
        if applyReady {
            // Changes are waiting: one clear button pushes them to the pad (⌘S).
            Button { model.syncNow() } label: {
                Label("Apply to Pad", systemImage: "arrow.down.circle.fill")
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .help(help)
        } else {
            Button { if model.canSync { model.syncNow() } } label: {
                HStack(spacing: 5) {
                    if sync.syncing {
                        ProgressView().controlSize(.mini)
                    } else {
                        Circle().fill(color).frame(width: 7, height: 7)
                    }
                    Text(text).font(.callout)
                }
                .padding(.horizontal, 4)
            }
            .help(help)
        }
    }

    /// Auto-sync off, the pad's copy is out of date and a write is possible.
    private var applyReady: Bool {
        !model.autoSync && model.canSync && !sync.syncing && sync.state.needsSync
    }

    private var pending: Bool { sync.state.needsSync || store.dirty }

    private var text: String {
        if store.hasErrors { return "Fix errors to sync" }
        switch sync.state {
        case .noDrive: return "Pad not connected"
        case .inSync: return store.dirty ? (model.autoSync ? "Saving…" : "Saved locally") : "Synced"
        case .differs, .missing: return model.autoSync ? "Syncing soon" : "Apply to Pad"
        case .error: return "Sync error"
        }
    }

    private var color: Color {
        if store.hasErrors { return .red }
        switch sync.state {
        case .inSync: return pending ? .orange : .green
        case .differs, .missing: return .orange
        case .noDrive: return .gray
        case .error: return .red
        }
    }

    private var help: String {
        var s = sync.state.title
        s += model.autoSync ? "\nAuto-sync is on: changes are written to the pad shortly after you make them." : "\nChanges are kept on this Mac until you click Apply to Pad (⌘S). Turn on automatic sending in Settings › General."
        if let e = model.lastSyncError { s += "\n\(e)" }
        if let d = sync.lastSync { s += "\nLast sync: \(d.formatted(date: .omitted, time: .standard))" }
        return s
    }
}

// MARK: - Settings pages

/// The app's settings, shown as pages in the main window's sidebar ("Settings" group).
/// They live in the main window, so they get every environment object MainWindow is given
/// (`environmentObjects(_:)`): no separate hosting root that could miss one.
enum SettingsPage: String, CaseIterable, Identifiable, Hashable {
    case general, meetings, pad, screen, device
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .meetings: return "Meetings"
        case .pad: return "Pad"
        case .screen: return "Screen & Screensaver"
        case .device: return "Device"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .meetings: return "video"
        case .pad: return "dial.medium"
        case .screen: return "display"
        case .device: return "cable.connector"
        }
    }
}

struct SettingsPageView: View {
    let page: SettingsPage

    var body: some View {
        content
            .navigationTitle(page.title)
            .navigationSubtitle("Settings")
    }

    @ViewBuilder private var content: some View {
        switch page {
        case .general: GeneralSettings()
        case .meetings: MeetingSettings()
        case .pad: PadSettings()
        case .screen: ScreenPane()
        case .device: DeviceSettings()
        }
    }
}

/// The pad's screen care (screensaver, dim / sleep / off, boot animation). Edits
/// `store.doc.settings`, so changes autosave and sync like any other edit.
struct ScreenPane: View {
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var link: DeviceLink

    var body: some View {
        Form {
            ScreenSettingsSection(settings: $store.doc.settings, link: link)
            Section {
                HStack {
                    Button("Sleep Pad Screen Now") { link.sleepPadScreen() }
                        .disabled(!link.connected || link.padAsleep)
                        .help("Starts the screensaver now; a key press or knob turn wakes the pad")
                    Spacer()
                    SyncStatusView()
                }
            } footer: {
                Text("These settings are saved with your profiles and sent to the pad like any other change. The screensaver can also be changed from the menu bar's Screensaver menu.")
                    .font(.caption).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Device pane

struct DevicePane: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var link: DeviceLink
    @EnvironmentObject var sync: DeviceSync
    @EnvironmentObject var meeting: MeetingMonitor
    @State private var confirmRestore = false
    @State private var showHeartbeats = false

    var body: some View {
        Form {
            Section("Pad") {
                LabeledContent("Status") {
                    HStack {
                        StatusDot(color: link.connected ? .green : (link.portOpen ? .yellow : .gray))
                        Text(link.connected ? "Connected" : (link.portOpen ? "Port open, waiting for reply" : "Not connected"))
                    }
                }
                LabeledContent("Firmware", value: link.firmwareVersion.map { "\($0) (protocol \(link.protocolVersion ?? "?"))" } ?? "—")
                LabeledContent("Port", value: link.portPath ?? (link.portOverride.map { "\($0) (CUTPAD_PORT)" } ?? "—"))
                LabeledContent("Profiles on pad", value: link.deviceProfileCount.map(String.init) ?? "—")
                LabeledContent("Active profile") {
                    HStack {
                        Text(link.currentProfileName.map { "\($0) (\(link.currentProfileId ?? ""))" } ?? "—")
                        if let pin = link.pinnedId { Label("pinned \(pin)", systemImage: "pin.fill").foregroundStyle(.orange) }
                    }
                }
                LabeledContent("Frontmost app sent", value: link.frontmostBundleId ?? "—")
                LabeledContent("Meeting") {
                    Text(meeting.inMeeting && meeting.meetingProfileId != nil
                         ? "In a meeting · \(meeting.meetingHost ?? meeting.meetingProfileId!)"
                         : (meeting.micInUse || meeting.cameraInUse ? "Mic/camera in use (no meeting)" : "None"))
                }
                if let e = link.lastError {
                    LabeledContent("Last device error") { Text(e).foregroundStyle(.red).textSelection(.enabled) }
                }
                HStack {
                    Button("Reconnect") { link.send("HELLO") }.disabled(!link.portOpen)
                    Button("Reload Pad") { link.reload() }.disabled(!link.connected)
                        .help("Restarts the pad's code (RELOAD)")
                    Spacer()
                    Menu("Switch Profile") {
                        ForEach(store.doc.profiles.filter(\.enabled)) { p in Button(p.name) { link.selectProfile(p.id) } }
                    }
                    .fixedSize()
                    .disabled(!link.connected)
                }
            }

            BrowserExtensionSection()

            Section {
                LabeledContent("Profiles on the pad", value: sync.locationText)
                LabeledContent("Device copy") {
                    HStack {
                        Image(systemName: syncIcon).foregroundStyle(syncColor)
                        Text(sync.state.title)
                    }
                }
                DeviceProfilesRows()
                if let d = sync.lastSync {
                    LabeledContent("Last sync", value: d.formatted(date: .omitted, time: .standard))
                }
                if let e = model.lastSyncError {
                    Text(e).foregroundStyle(.red).font(.callout)
                }
                Toggle("Auto-sync on save", isOn: $model.autoSync)
                    .help("Writes to the pad shortly after each change. Each write restarts the pad's code.")
                HStack {
                    Button {
                        model.syncNow()
                    } label: { Label("Sync to Device", systemImage: "arrow.down.doc") }
                        .disabled(!model.canSync)
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                    Spacer()
                    Button("Show Local File") { NSWorkspace.shared.activateFileViewerSelecting([store.fileURL]) }
                }
            } header: { Text("Profiles on the pad") } footer: {
                Text("Local copy: \(store.fileURL.path)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }

            let general = store.issues.filter { $0.profileUID == nil }
            if !store.issues.isEmpty {
                Section("Problems (\(store.issues.count))") {
                    ForEach(general + store.issues.filter { $0.profileUID != nil }) { issue in
                        Label(issue.message, systemImage: issue.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(issue.severity == .error ? .red : .orange)
                    }
                }
            }

            Section {
                ConsoleView(console: link.console)
                    .frame(height: 260)
                HStack {
                    Button("Clear") { link.clearLog() }
                    Spacer()
                    if let r = model.lastRunResult { Text("Last RUN: \(r)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
            } header: { Text("Console") }

            Section("Maintenance") {
                Button("Restore Default Profiles…", role: .destructive) { confirmRestore = true }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("CutPad")
        .navigationSubtitle(link.connected ? "Connected" : "Not connected")
        .confirmationDialog("Replace all profiles and settings with the defaults?", isPresented: $confirmRestore) {
            Button("Restore Defaults", role: .destructive) { model.restoreDefaults() }
        } message: {
            Text("Your current profiles will be overwritten. Sync afterwards to update the pad.")
        }
    }

    private var syncIcon: String {
        switch sync.state {
        case .inSync: return "checkmark.circle.fill"
        case .differs, .missing: return "exclamationmark.circle.fill"
        case .noDrive: return "externaldrive.badge.xmark"
        case .error: return "xmark.octagon.fill"
        }
    }
    private var syncColor: Color {
        switch sync.state {
        case .inSync: return .green
        case .differs, .missing: return .orange
        case .noDrive: return .secondary
        case .error: return .red
        }
    }
}

struct ConsoleView: View {
    @ObservedObject var console: DeviceConsole
    private var entries: [LogEntry] { console.entries }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(entries) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(e.date.formatted(date: .omitted, time: .standard))
                                .foregroundStyle(.tertiary)
                            Text(prefix(e.kind)).foregroundStyle(color(e.kind)).frame(width: 18, alignment: .leading)
                            Text(e.text).foregroundStyle(e.kind == .error ? .red : .primary)
                                .textSelection(.enabled)
                        }
                        .font(.system(size: 11, design: .monospaced))
                        .id(e.id)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .onChange(of: entries.last?.id) { _, id in
                if let id { proxy.scrollTo(id, anchor: .bottom) }
            }
            .overlay {
                if entries.isEmpty {
                    Text("No traffic yet").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func prefix(_ k: LogEntry.Kind) -> String {
        switch k { case .rx: return "←"; case .tx: return "→"; case .info: return "•"; case .error: return "!" }
    }
    private func color(_ k: LogEntry.Kind) -> Color {
        switch k { case .rx: return .blue; case .tx: return .green; case .info: return .secondary; case .error: return .red }
    }
}
