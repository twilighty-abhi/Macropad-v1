import CutPadSystem
import ServiceManagement
import SwiftUI

// Settings pages (General / Meetings / Pad / Screen / Device). They are shown in the main
// window's sidebar "Settings" group (SettingsPageView in MainWindow.swift); there is no
// separate Settings window.

// MARK: - Shared bits

/// Picker of profiles by name with their colour ("EDIT" with a blue dot), not raw ids.
/// Takes the store explicitly rather than from the environment: it is used inside `Table`
/// cells (Meetings), which are separately hosted and crashed reading an @EnvironmentObject.
struct SetupProfilePicker: View {
    @ObservedObject var store: ProfileStore
    let title: String
    @Binding var selection: String
    var labelsHidden = false

    var body: some View {
        let p = Picker(title, selection: $selection) {
            ForEach(store.doc.profiles) { p in
                Label { Text(p.enabled ? p.name : "\(p.name) (off, not on pad)") } icon: { Image(nsImage: SetupSwatch.image(p.color)) }.tag(p.id)
            }
            if !selection.isEmpty, store.profile(id: selection) == nil {
                Text("Missing profile “\(selection)”").tag(selection)
            }
        }
        if labelsHidden { p.labelsHidden() } else { p }
    }
}

/// Non-template coloured circle images for menus and pickers (SwiftUI shapes don't show
/// inside NSMenu items).
@MainActor
enum SetupSwatch {
    private static var cache: [String: NSImage] = [:]
    static func image(_ hex: String, size: CGFloat = 10) -> NSImage {
        let key = "\(hex)@\(size)"
        if let i = cache[key] { return i }
        let rgb = hexColor(hex) ?? (0.5, 0.5, 0.5)
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { r in
            NSColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1).setFill()
            let path = NSBezierPath(ovalIn: r.insetBy(dx: 0.5, dy: 0.5))
            path.fill()
            NSColor.black.withAlphaComponent(0.2).setStroke()
            path.lineWidth = 0.5
            path.stroke()
            return true
        }
        img.isTemplate = false
        if cache.count > 64 { cache.removeAll() }
        cache[key] = img
        return img
    }
}

private struct Footnote: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - General

struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?
    /// Shared with the editor (ProfileEditor's @AppStorage("pressToSelect")).
    @AppStorage("pressToSelect") private var pressToSelect = true

    var body: some View {
        Form {
            Section {
                Toggle("Open CutPad when I log in", isOn: Binding(get: { launchAtLogin }, set: setLaunch))
                if SMAppService.mainApp.status == .requiresApproval {
                    Text("Approve CutPad in System Settings › General › Login Items.").font(.caption).foregroundStyle(.orange)
                }
                if let e = loginError { Text(e).font(.caption).foregroundStyle(.red) }
            } footer: {
                Footnote("The pad keeps working without CutPad, but it can only switch profiles by app and run Mac actions while CutPad is running.")
            }
            Section {
                Toggle("Send changes to the pad automatically", isOn: $model.autoSync)
                LabeledContent("Now") { SyncStatusView() }
            } footer: {
                Footnote("Off (the default): your edits are saved on this Mac and go to the pad when you click Apply to Pad in the toolbar (⌘S) or Apply Changes to Pad in the menu bar. On: CutPad sends them a moment after you stop editing. Each send copies the profiles to the pad over USB, and the pad restarts its code for a moment to load them.")
            }
            Section {
                Toggle("Press a key on the pad to select it in the editor", isOn: $pressToSelect)
            } footer: {
                Footnote("While the editor is open, pressing a pad key or the knob jumps to its settings.")
            }
            Section {
                HStack {
                    Button("Open Setup Checklist…") { WindowTracker.shared.showSetup(model) }
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
    }

    private func setLaunch(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = error.localizedDescription
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}

// MARK: - Meetings

struct MeetingRow: Identifiable, Equatable {
    let id = UUID()
    var host: String
    var profile: String
}

struct MeetingSettings: View {
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var meeting: MeetingMonitor
    @State private var rows: [MeetingRow] = []
    @State private var selectedRow: MeetingRow.ID?

    var body: some View {
        Form {
            Section {
                Toggle("Switch the pad to a meeting profile during calls", isOn: $store.doc.settings.autoMeeting)
                SetupProfilePicker(store: store, title: "When the call's site isn't listed below, use", selection: $store.doc.settings.meetingDefault)
                    .disabled(!store.doc.settings.autoMeeting)
                LabeledContent("Now", value: status)
            } footer: {
                Footnote("While a call is on, the pad stays on the meeting profile whatever app you're in, and goes back when the call ends.")
            }
            Section {
                Table($rows, selection: $selectedRow) {
                    TableColumn("Website") { $r in
                        TextField("", text: $r.host, prompt: Text("meet.google.com")).textFieldStyle(.plain).labelsHidden()
                    }
                    TableColumn("Profile") { $r in
                        SetupProfilePicker(store: store, title: "", selection: $r.profile, labelsHidden: true)
                    }
                    .width(min: 150, ideal: 170)
                }
                .frame(minHeight: 120)
                HStack {
                    Button { rows.append(MeetingRow(host: "", profile: store.doc.settings.meetingDefault)) } label: { Image(systemName: "plus") }
                        .help("Add a website")
                    Button { rows.removeAll { $0.id == selectedRow } } label: { Image(systemName: "minus") }
                        .disabled(selectedRow == nil).help("Remove the selected website")
                    Spacer()
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Which profile for which call")
            } footer: {
                Footnote("A call on meet.google.com uses the profile next to it; zoom.us covers Zoom in the browser. A website also matches its subdomains.")
            }
            BrowserExtensionSection()
        }
        .formStyle(.grouped)
        .onAppear(perform: load)
        .onChange(of: rows) { _, new in
            var d: [String: String] = [:]
            for r in new {
                let h = r.host.trimmingCharacters(in: .whitespaces).lowercased()
                if !h.isEmpty { d[h] = r.profile }
            }
            if d != store.doc.settings.meetingUrls { store.doc.settings.meetingUrls = d }
        }
    }

    private var status: String {
        let name = { (id: String) in store.profile(id: id)?.name ?? id }
        if meeting.inMeeting, let p = meeting.meetingProfileId {
            return "In a call (\(meeting.meetingHost ?? "browser")) → \(name(p))"
        }
        if meeting.inMeeting || meeting.micInUse { return "Mic in use, no call found" }
        return "No call"
    }

    private func load() {
        rows = store.doc.settings.meetingUrls.sorted { $0.key < $1.key }.map { MeetingRow(host: $0.key, profile: $0.value) }
    }
}

// MARK: - Pad

struct PadSettings: View {
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var link: DeviceLink

    static let fastSpinRange: ClosedRange<Double> = 10...120
    static let tapRange: ClosedRange<Double> = 200...1000
    static let doubleTapRange = Double(Settings.doubleTapRange.lowerBound)...Double(Settings.doubleTapRange.upperBound)

    var body: some View {
        Form {
            Section {
                SetupSliderRow(title: "Light brightness",
                          value: Binding(get: { store.doc.settings.brightness },
                                         set: { store.doc.settings.brightness = ($0 * 20).rounded() / 20 }), range: 0...1,
                          text: { "\(Int(($0 * 100).rounded()))%" },
                          lowLabel: "Off", highLabel: "Bright")
            } footer: {
                Footnote("The colour light on the pad shows the current profile's colour. Lower is easier on the eyes; 15% is plenty indoors.")
            }
            Section {
                SetupSliderRow(title: "Fast spin",
                          value: intBinding($store.doc.settings.fastSpinMs, Self.fastSpinRange, step: 5), range: Self.fastSpinRange,
                          text: { "\(Int($0)) ms" },
                          lowLabel: "Only very fast", highLabel: "Easily")
            } footer: {
                Footnote("Some knobs do something bigger when you spin them quickly (e.g. jump by a second instead of a frame). A turn counts as fast when clicks come closer together than this. Raise it if fast spins are hard to trigger; lower it if normal turns jump.")
            }
            Section {
                SetupSliderRow(title: "Knob tap",
                          value: intBinding($store.doc.settings.knobTapMs, Self.tapRange, step: 25), range: Self.tapRange,
                          text: { "\(Int($0)) ms" },
                          lowLabel: "Quick taps", highLabel: "Slow taps")
            } footer: {
                Footnote("A knob press shorter than this is a tap. Holding it longer (and turning) picks a profile instead.")
            }
            Section {
                SetupSliderRow(title: "Double-click speed",
                          value: intBinding($store.doc.settings.doubleTapMs, Self.doubleTapRange, step: 25), range: Self.doubleTapRange,
                          text: { "\(Int($0)) ms" },
                          lowLabel: "Fast", highLabel: "Relaxed")
            } footer: {
                Footnote("How long after you let go a second click still counts as a double click. Only keys (and the knob) that have a double-click action wait this long before a single click fires; all other keys stay instant. 300 ms suits most people.")
            }
            Section {
                Picker("Knob profile picker", selection: $store.doc.settings.pickerMode) {
                    Text("Smart (current app's profiles + manual ones)").tag("smart")
                    Text("All profiles").tag("all")
                    if !Settings.pickerModes.contains(store.doc.settings.pickerMode) {
                        Text("Unknown “\(store.doc.settings.pickerMode)”").tag(store.doc.settings.pickerMode)
                    }
                }
            } footer: {
                Footnote("Hold the knob and turn to pick a profile. Smart lists the profiles for the app in front plus the ones you pick by hand (no apps); each profile's Knob picker setting can change that. All lists every profile on the pad. Without CutPad running on the Mac, the pad lists all of them.")
            }
            Section {
                SetupProfilePicker(store: store, title: "For apps without their own profile", selection: $store.doc.settings.fallbackProfile)
            } footer: {
                Footnote("When you're in an app that no profile is set up for, the pad shows this profile.")
            }
            Section {
                LabeledContent("Pad") { SyncStatusView() }
            } footer: {
                Footnote("These settings are saved with your profiles and sent to the pad like any other change.")
            }
        }
        .formStyle(.grouped)
    }

    /// Slider value for an Int setting, rounded to `step` (sliders have no step so they show no tick marks).
    private func intBinding(_ b: Binding<Int>, _ r: ClosedRange<Double>, step: Double) -> Binding<Double> {
        Binding(get: { min(max(Double(b.wrappedValue), r.lowerBound), r.upperBound) },
                set: { let v = Int(($0 / step).rounded() * step); if v != b.wrappedValue { b.wrappedValue = v } })
    }
}

/// Screen care: boot animation, dim / sleep / off timers, screensaver, light while asleep.
struct ScreenSettingsSection: View {
    @Binding var settings: Settings
    @ObservedObject var link: DeviceLink

    static let dimChoices = [0, 15, 30, 60, 120, 300, 600, 1800, 3600]
    static let sleepChoices = [0, 15, 30, 60, 120, 300, 600, 1800, 3600, 7200]
    static let offChoices = [0, 300, 600, 1800, 3600, 7200, 14400, 28800, 86400]
    static let saverNames = ["snake": "Snake", "bounce": "Bounce", "stars": "Stars", "life": "Game of Life",
                                     "matrix": "Matrix rain", "pong": "Pong", "lines": "Lines", "fireworks": "Fireworks",
                                     "about": "About this pad (made by Abhiram, device stats)",
                                     "cycle": "Cycle (a different one each time)", "off": "Off (blank screen)"]

    var body: some View {
        Section {
            HStack {
                Toggle("Boot animation", isOn: $settings.bootAnimation)
                Button("Play") { link.previewBootAnimation() }
                    .disabled(!link.connected)
                    .help("Plays the boot animation on the pad now")
            }
            SetupDurationPicker(title: "Dim after", seconds: $settings.screenDimSec, choices: Self.dimChoices)
            SetupDurationPicker(title: "Sleep after", seconds: $settings.screenSleepSec, choices: Self.sleepChoices)
            HStack {
                Picker("Screensaver", selection: $settings.screenSaver) {
                    ForEach(Settings.screenSavers, id: \.self) { Text(Self.saverNames[$0] ?? $0).tag($0) }
                    if !Settings.screenSavers.contains(settings.screenSaver) {
                        Text("Unknown “\(settings.screenSaver)”").tag(settings.screenSaver)
                    }
                }
                .disabled(settings.screenSleepSec == 0)
                Button("Preview") { link.previewSaver(settings.screenSaver) }
                    .disabled(!link.connected || settings.screenSaver == "off" || !Settings.screenSavers.contains(settings.screenSaver))
                    .help("Shows the screensaver on the pad for 10 seconds (press any key to stop)")
            }
            HStack {
                Picker("When the Mac sleeps", selection: $settings.macSleepScreen) {
                    ForEach(Settings.screenSavers, id: \.self) { Text(Self.saverNames[$0] ?? $0).tag($0) }
                    if !Settings.screenSavers.contains(settings.macSleepScreen) {
                        Text("Unknown “\(settings.macSleepScreen)”").tag(settings.macSleepScreen)
                    }
                }
                Button("Preview") { link.previewSaver(settings.macSleepScreen) }
                    .disabled(!link.connected || settings.macSleepScreen == "off" || !Settings.screenSavers.contains(settings.macSleepScreen))
                    .help("Shows it on the pad for 10 seconds (press any key to stop)")
            }
            .help("Shown when the Mac's display sleeps or the screen locks. About: who made the pad and live facts about it (chip, temperature, uptime, key presses).")
            SetupDurationPicker(title: "Turn off after", seconds: $settings.screenOffSec, choices: Self.offChoices)
                .disabled(settings.screenSleepSec == 0 || settings.screenSaver == "off")
            Toggle("Light off while asleep", isOn: $settings.ledSleep)
            if link.connected {
                LabeledContent("Pad screen", value: link.padAsleep ? "Asleep" : "On")
            }
        } header: {
            Text("Screen")
        } footer: {
            Footnote("OLED screens wear in (burn in) where the same thing stays lit for a long time. When the pad is idle it dims, then shows a moving screensaver, then turns the screen off. A key press or knob turn wakes it; that press does nothing else. The pad also sleeps while your Mac's display is off or locked. Times count from the last thing you did on the pad.")
        }
    }
}

/// Picker of idle times ("Never" for 0); keeps a value set elsewhere (e.g. the CLI) selectable.
struct SetupDurationPicker: View {
    let title: String
    @Binding var seconds: Int
    let choices: [Int]

    var body: some View {
        Picker(title, selection: $seconds) {
            ForEach(choices, id: \.self) { Text(Self.text($0)).tag($0) }
            if !choices.contains(seconds) { Text(Self.text(seconds)).tag(seconds) }
        }
    }

    static func text(_ s: Int) -> String {
        if s <= 0 { return "Never" }
        if s % 3600 == 0 { return s == 3600 ? "1 hour" : "\(s / 3600) hours" }
        if s % 60 == 0 { return s == 60 ? "1 minute" : "\(s / 60) minutes" }
        return "\(s) seconds"
    }
}

struct SetupSliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let text: (Double) -> String
    var lowLabel = ""
    var highLabel = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title)
                Spacer()
                Text(text(value)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range) {
                EmptyView()
            } minimumValueLabel: {
                Text(lowLabel).font(.caption).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text(highLabel).font(.caption).foregroundStyle(.secondary)
            }
            .labelsHidden()
        }
    }
}

// MARK: - Device

struct DeviceSettings: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var link: DeviceLink
    @EnvironmentObject var sync: DeviceSync
    @State private var confirmRestore = false
    @State private var showLog = false

    var body: some View {
        Form {
            Section {
                LabeledContent("Status") {
                    HStack(spacing: 6) {
                        Circle().fill(link.connected ? Color.green : (link.portOpen ? .yellow : .gray)).frame(width: 8, height: 8)
                        Text(link.connected ? (link.padAsleep ? "Connected, pad screen asleep" : "Connected")
                                            : (link.portOpen ? "Port open, not answering" : "Not connected"))
                    }
                }
                LabeledContent("Firmware", value: link.firmwareVersion ?? "—")
                LabeledContent("Showing", value: model.currentDeviceProfile?.name ?? link.currentProfileName ?? "—")
                LabeledContent("Profiles sent via", value: sync.locationText)
                HStack {
                    Button("Reload Pad") { link.reload() }
                        .disabled(!link.connected)
                        .help("Restarts the pad's code, like unplugging it")
                    Button("Reconnect") { link.connectIfNeeded(); link.send("HELLO") }
                    Button("Show CIRCUITPY Drive") { link.showDrive() }
                        .disabled(!link.connected || !link.fileTransfer)
                        .help("Restarts the pad with its CIRCUITPY drive visible, for firmware updates. Unplug or reset the pad to hide it again.")
                    Spacer()
                }
            } header: { Text("Pad") } footer: {
                Footnote("The pad keeps its CIRCUITPY drive hidden, so macOS doesn't mount a disk; CutPad sends profiles over USB. To update the firmware, click Show CIRCUITPY Drive (or hold the knob down while plugging the pad in); the drive stays until the pad is unplugged.")
            }
            Section("Profiles on the pad") {
                LabeledContent("Sync") { SyncStatusView() }
                DeviceProfilesRows()
                if let d = sync.lastSync {
                    LabeledContent("Last sent", value: d.formatted(date: .omitted, time: .shortened))
                }
                HStack {
                    Button("Sync Now") { model.syncNow() }.disabled(!model.canSync)
                    Spacer()
                    Button("Show Profiles File") { NSWorkspace.shared.activateFileViewerSelecting([store.fileURL]) }
                }
            }
            Section {
                HStack {
                    Button("Import Profiles…") { ProfileTransferUI.importAndShow(model) }
                    Button("Export All Profiles…") { ProfileTransferUI.exportAll(from: store) }
                    Spacer()
                }
            } header: { Text("Share and back up") } footer: {
                Footnote("Exported .cutpad files hold your profiles. Importing adds them next to yours; nothing is replaced (a clashing profile gets a “2”).")
            }
            Section {
                DisclosureGroup("Pad log", isExpanded: $showLog) {
                    if showLog {
                        SetupConsoleView(console: link.console).frame(height: 200)
                        HStack {
                            Button("Clear") { link.clearLog() }
                            Spacer()
                            if let r = model.lastRunResult { Text("Last action: \(r)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                }
            } footer: {
                Footnote("What CutPad and the pad say to each other. Useful when something doesn't work.")
            }
            Section {
                HStack {
                    Button("Restore Default Profiles…", role: .destructive) { confirmRestore = true }
                    Spacer()
                }
            } footer: {
                Footnote("Puts back the profiles CutPad came with. Your current ones are replaced; export them first if you want to keep them.")
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Replace all profiles and settings with the defaults?", isPresented: $confirmRestore) {
            Button("Restore Defaults", role: .destructive) { model.restoreDefaults() }
            Button("Export First…") { ProfileTransferUI.exportAll(from: store) }
        } message: {
            Text("Your current profiles will be replaced. This can't be undone.")
        }
    }
}

/// Device traffic log (own copy so Settings doesn't depend on the editor's views).
struct SetupConsoleView: View {
    @ObservedObject var console: DeviceConsole

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(console.entries) { e in
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(e.date.formatted(date: .omitted, time: .standard)).foregroundStyle(.tertiary)
                            Text(Self.prefix(e.kind)).foregroundStyle(Self.color(e.kind)).frame(width: 14, alignment: .leading)
                            Text(e.text).foregroundStyle(e.kind == .error ? .red : .primary).textSelection(.enabled)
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
            .onChange(of: console.entries.last?.id) { _, id in if let id { proxy.scrollTo(id, anchor: .bottom) } }
            .overlay { if console.entries.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) } }
        }
    }

    static func prefix(_ k: LogEntry.Kind) -> String {
        switch k { case .rx: return "←"; case .tx: return "→"; case .info: return "•"; case .error: return "!" }
    }
    static func color(_ k: LogEntry.Kind) -> Color {
        switch k { case .rx: return .blue; case .tx: return .green; case .info: return .secondary; case .error: return .red }
    }
}
