// Wires the pieces together: profile store, device link, meeting monitor, drive sync.
// Implements label/state binds (mic, cam, clock), meeting-mode pinning (heuristic §5 or
// browser extension bridge §6) and RUN execution.
import AppKit
import Combine
import CryptoKit
import CutPadSystem
import Foundation

@MainActor
final class AppModel: ObservableObject {
    let store: ProfileStore
    let link: DeviceLink
    let meeting: MeetingMonitor
    let bridge: MeetingBridge
    let output: OutputVolumeMonitor
    let sync: DeviceSync
    let defaults: UserDefaults

    /// Auto-sync: off by default, so edits collect until "Apply to Pad" (each pad write reloads it).
    /// Stored under a new key so an old "on" from before this default changed is not carried over.
    @Published var autoSync: Bool {
        didSet {
            guard autoSync != oldValue else { return }
            defaults.set(autoSync, forKey: Self.autoSyncKey)
            if autoSync, pendingSync { scheduleAutoSync(after: 0.1) } else if !autoSync { autoSyncWork?.cancel(); autoSyncWork = nil }
            updateSyncStatus()
        }
    }
    @Published private(set) var lastSyncError: String? { didSet { if lastSyncError != oldValue { updateSyncStatus() } } }
    /// One line of sync state for every view that shows it (menu bar, editor, Setup, Settings).
    @Published private(set) var syncStatus: SyncStatus = .noPad(padOnline: false)
    /// Local edits not yet written to the pad (persisted: edits made while the pad was away
    /// are synced when it comes back, even after a relaunch).
    private(set) var pendingSync: Bool {
        get { pendingDefaultsKey.map { defaults.bool(forKey: $0) } ?? pendingInMemory }
        set {
            guard newValue != pendingSync else { return }
            if let k = pendingDefaultsKey { defaults.set(newValue, forKey: k) } else { pendingInMemory = newValue }
        }
    }
    private var pendingInMemory = false
    /// Persisted for the real profiles file; per file in injected defaults (tests); in memory
    /// for other files in the standard defaults (so test stores don't leave keys behind).
    private var pendingDefaultsKey: String? {
        if store.fileURL == ProfileStore.defaultFileURL { return Self.pendingKey }
        return defaults === UserDefaults.standard ? nil : "\(Self.pendingKey):\(store.fileURL.path)"
    }
    static let autoSyncKey = "autoSyncOnChange"
    static let pendingKey = "sync.pending"
    /// Quiet time after the last edit before auto-sync writes the pad (each write restarts its code).
    var autoSyncDelay: TimeInterval = 1.5
    @Published private(set) var lastRunResult: String?
    @Published private(set) var clockText = AppModel.clockString()

    /// Device → app profile sync (§7).
    enum DeviceProfiles: Equatable {
        case unknown                 // no drive / no file / not checked yet
        case same
        case differs(ProfilesDoc)    // needs a decision: Import from device or Send to device
        case unreadable(String)      // device copy doesn't decode
    }
    @Published private(set) var deviceProfiles: DeviceProfiles = .unknown { didSet { if deviceProfiles != oldValue { updateSyncStatus() } } }
    @Published private(set) var lastImportNote: String?

    private var bag = Set<AnyCancellable>()
    private var lastBinds: [Int: BindValue] = [:]
    private var lastValue: String??               // .none = device has none (after PROFILE)
    private var lastValueSent = Date.distantPast
    private var valueWork: DispatchWorkItem?
    static let valueMinInterval: TimeInterval = 0.1   // ≤ ~10 VALUE lines/s while the knob spins
    static let seenDefaultsKey = "seenDefaultProfileHashes"
    private var lastSentPin: String??          // .none = unknown (never sent on this connection)
    private var clockTimer: Timer?
    private var syncTimer: Timer?
    private var volumeObservers: [NSObjectProtocol] = []
    private var menuObserver: NSObjectProtocol?
    /// The editor window is open (it shows live sync state and a clock preview).
    private var windowOpen = false
    private var autoSyncWork: DispatchWorkItem?
    private var started = false

    struct BindValue: Equatable { var label: String; var inverted: Bool }

    init(store: ProfileStore? = nil, link: DeviceLink? = nil,
         meeting: MeetingMonitor? = nil, sync: DeviceSync? = nil, bridge: MeetingBridge? = nil,
         output: OutputVolumeMonitor? = nil, defaults: UserDefaults = .standard) {
        self.store = store ?? ProfileStore()
        self.link = link ?? DeviceLink()
        self.meeting = meeting ?? MeetingMonitor()
        self.sync = sync ?? DeviceSync()
        self.bridge = bridge ?? MeetingBridge()
        self.output = output ?? OutputVolumeMonitor()
        self.defaults = defaults
        self.meeting.attach(bridge: self.bridge)
        self.autoSync = defaults.object(forKey: Self.autoSyncKey) as? Bool ?? false
        wire()
        updateSyncStatus()
    }

    // MARK: Startup

    func start(startMeetingMonitor: Bool = true, startBridge: Bool = true, startOutputMonitor: Bool = true) {
        guard !started else { return }
        started = true
        rememberBundledDefault()
        applyMeetingSettings(store.doc.settings)
        if startMeetingMonitor { meeting.start() }
        if startBridge { bridge.start() }
        if startOutputMonitor { output.start() }
        link.start()
        sync.refresh(doc: store.doc)
        updateClockTimer()
        watchDrive()
    }

    /// Re-checks the CIRCUITPY drive on volume mount/unmount/rename and when the menu opens,
    /// instead of polling; a 3 s poll runs only while the editor window is open (it shows the
    /// device copy's sync state live, e.g. after another tool wrote profiles.json).
    private func watchDrive() {
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSyncInBackground() }
            })
        }
        menuObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshSyncInBackground() }
        }
    }

    func refreshSync() { sync.refresh(doc: store.doc) }
    /// Same, with the drive read and compare off the main thread (menu opens, timers, mounts).
    func refreshSyncInBackground() { sync.refreshInBackground(doc: store.doc) }

    /// The editor window opened or closed.
    func setWindowOpen(_ open: Bool) {
        guard open != windowOpen else { return }
        windowOpen = open
        syncTimer?.invalidate(); syncTimer = nil
        if open {
            refreshSync()
            clockText = Self.clockString()
            let t = Timer(timeInterval: 3, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshSyncInBackground() }
            }
            t.tolerance = 0.5
            RunLoop.main.add(t, forMode: .common)
            syncTimer = t
        }
        updateClockTimer()
    }

    private func wire() {
        link.onHello = { [weak self] in
            guard let self else { return }
            self.updateClockTimer()
            self.lastBinds = [:]
            self.lastSentPin = .none
            self.updatePin(force: true)
            // A (re)started pad: fetch its copy again (padAppeared runs when it arrives). The last
            // known copy stays meanwhile, so a reload after Apply doesn't flash "not connected".
            if self.link.fileTransfer { self.link.requestFile() } else { self.sync.forgetSerialCopy(doc: self.store.doc); self.padAppeared() }
        }
        link.onProfile = { [weak self] _ in
            guard let self else { return }
            self.lastBinds = [:]          // device reset its overrides
            self.lastValue = .none
            self.updateClockTimer()
            self.pushBinds(force: true)
            self.pushValue(force: true)
        }
        link.onRun = { [weak self] action, raw in self?.run(action, raw: raw) }
        // Pads that hide their drive (§3 `FS`): profiles go over serial.
        sync.link = link
        link.onFile = { [weak self] data in
            guard let self else { return }
            let was = self.sync.reachable
            self.sync.received(data, doc: self.store.doc)
            // First copy: the $reachable sink runs padAppeared. A re-read (the pad reloaded): run it here.
            if was { self.padAppeared() }
        }
        link.onPut = { [weak self] err in
            guard let self else { return }
            self.sync.putFinished(err)
            if let err {
                self.lastSyncError = "The pad refused the profiles: \(err)"
                self.link.append(.error, "Sync failed: \(err)")
            }
            self.updateSyncStatus()
        }

        meeting.$micMuted.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.pushBinds() } }
            .store(in: &bag)
        // Call state from the extension (incl. optimistic toggles): push right away.
        // MeetingMonitor republishes on the same signal (it subscribed first, in attach).
        bridge.didChange
            .sink { [weak self] in DispatchQueue.main.async { self?.pushBinds() } }
            .store(in: &bag)
        meeting.$cameraInUse.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.pushBinds() } }
            .store(in: &bag)
        output.$volume.removeDuplicates().combineLatest(output.$muted.removeDuplicates()).dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.pushBinds(); self?.pushValue() } }
            .store(in: &bag)
        // Drive (re)mounted → compare its profiles with ours.
        sync.$reachable.removeDuplicates().dropFirst()
            .sink { [weak self] mounted in
                guard mounted else { self?.deviceProfiles = .unknown; self?.updateSyncStatus(); return }
                DispatchQueue.main.async { self?.padAppeared() }
            }
            .store(in: &bag)
        bridge.onLog = { [weak self] s in self?.link.append(.info, "bridge: \(s)") }

        store.$doc.map(\.settings).removeDuplicates().dropFirst()
            .sink { [weak self] s in
                DispatchQueue.main.async {
                    self?.applyMeetingSettings(s)
                    self?.updatePin()
                }
            }
            .store(in: &bag)

        // Binds may change while editing the active profile: push the difference.
        store.$doc.dropFirst()
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.pushBinds(); self?.pushValue(); self?.updateClockTimer() }
            }
            .store(in: &bag)
        link.$connected.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateClockTimer() } }
            .store(in: &bag)

        meeting.$inMeeting.combineLatest(meeting.$meetingProfileId).dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updatePin() } }
            .store(in: &bag)

        store.didSave
            .sink { [weak self] in self?.afterSave() }
            .store(in: &bag)

        // Every edit: mark pending and (re)start the auto-sync debounce.
        store.$doc.dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.noteEdit() } }
            .store(in: &bag)
        sync.$state.removeDuplicates().dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.updateSyncStatus() } }
            .store(in: &bag)
        link.$connected.removeDuplicates().dropFirst()
            .sink { [weak self] up in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if !up { self.sync.forgetSerialCopy(doc: self.store.doc) }   // unplugged: copy unknown
                    self.updateSyncStatus()
                }
            }
            .store(in: &bag)
    }

    private func applyMeetingSettings(_ s: Settings) {
        meeting.meetingUrls = s.meetingUrls
        meeting.meetingDefault = s.meetingDefault
    }

    // MARK: Binds (§5.3, §5.4)

    static func clockString(_ date: Date = Date()) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
    }

    /// Label overrides for a profile as the device should show them right now.
    func bindValues(for p: Profile) -> [Int: BindValue] {
        var out: [Int: BindValue] = [:]
        for (i, k) in p.keys.enumerated() {
            switch k.bind.flatMap(Bind.init(rawValue:)) {
            case .mic:
                let m = meeting.effectiveMicMuted
                if !m, bridge.activeCall == nil, meeting.meetingProfileId != nil {
                    // In a call but no extension: the site's own mute state can't be read.
                    out[i] = BindValue(label: "MIC ?", inverted: false)
                } else {
                    out[i] = BindValue(label: m ? "MUTED" : "MIC ON", inverted: m)
                }
            case .cam:
                // §7: the call's camera if a bridge call exists (CAM ? if it doesn't know),
                // else whether any camera is running on this Mac.
                let on: Bool? = bridge.activeCall != nil ? meeting.camOn : meeting.cameraInUse
                switch on {
                case true?: out[i] = BindValue(label: "CAM ON", inverted: false)
                case false?: out[i] = BindValue(label: "CAM OFF", inverted: true)
                case nil: out[i] = BindValue(label: "CAM ?", inverted: false)
                }
            case .speaker:
                out[i] = BindValue(label: output.muted ? "MUTED" : "MUTE", inverted: output.muted)
            case .clock: out[i] = BindValue(label: Self.clockString(), inverted: false)
            case nil: break
            }
        }
        return out
    }

    func pushBinds(force: Bool = false) {
        guard link.connected, let pid = link.currentProfileId else { return }
        let want = store.profile(id: pid).map(bindValues(for:)) ?? [:]
        if !force && want == lastBinds { return }
        for slot in Set(want.keys).union(lastBinds.keys).sorted() {
            let new = want[slot], old = force ? nil : lastBinds[slot]
            if new == old { continue }
            if let new {
                link.setLabel(.key(slot), new.label)
                if let k = store.profile(id: pid)?.keys[slot],
                   k.bind.flatMap(Bind.init(rawValue:)).map({ $0 != .clock }) == true || old?.inverted == true || force {
                    link.setState(.key(slot), new.inverted)
                }
            } else {
                link.setLabel(.key(slot), "")
                link.setState(.key(slot), false)
            }
        }
        lastBinds = want
    }

    // MARK: Live VALUE (§7)

    /// True if the profile's knob turns are the system volume media keys.
    static func isVolumeKnob(_ p: Profile) -> Bool {
        p.knob.turn.left == .media("VOLUME_DECREMENT") && p.knob.turn.right == .media("VOLUME_INCREMENT")
    }

    /// The VALUE payload for a profile right now (nil = none).
    func valueLine(for p: Profile) -> String? {
        guard Self.isVolumeKnob(p) else { return nil }
        guard let v = output.volume else { return "- NO VOL" }
        let pct = Int((v * 100).rounded())
        return output.muted ? "\(pct) MUTED" : "\(pct) VOL \(pct)%"
    }

    func pushValue(force: Bool = false) {
        guard link.connected, let pid = link.currentProfileId else { return }
        let want = store.profile(id: pid).flatMap(valueLine(for:))
        if !force, case .some(let sent) = lastValue, sent == want { return }
        if !force, lastValue == nil, want == nil { return }     // device already has none
        let wait = Self.valueMinInterval - Date().timeIntervalSince(lastValueSent)
        if wait > 0 && !force {
            // Trailing update so the last value while spinning is always sent.
            if valueWork == nil {
                let w = DispatchWorkItem { [weak self] in
                    MainActor.assumeIsolated { self?.valueWork = nil; self?.pushValue() }
                }
                valueWork = w
                DispatchQueue.main.asyncAfter(deadline: .now() + wait, execute: w)
            }
            return
        }
        valueWork?.cancel(); valueWork = nil
        if want == nil && lastValue == nil { return }
        link.setValue(want)
        lastValue = .some(want)
        lastValueSent = Date()
    }

    /// The device's current profile has a `bind:"clock"` key.
    private var clockBindActive: Bool {
        guard link.connected, let p = currentDeviceProfile else { return false }
        return p.keys.contains { $0.bind == Bind.clock.rawValue }
    }

    /// Runs the minute timer only while something shows the clock: a clock bind on the pad's
    /// current profile, or the editor window (its mockup previews bind labels).
    private func updateClockTimer() {
        let need = clockBindActive || windowOpen
        if need == (clockTimer != nil) { return }
        if need { scheduleClock() } else { clockTimer?.invalidate(); clockTimer = nil }
    }

    private func scheduleClock() {
        clockTimer?.invalidate()
        let now = Date()
        let next = Calendar.current.nextDate(after: now, matching: DateComponents(second: 0), matchingPolicy: .nextTime) ?? now.addingTimeInterval(60)
        let t = Timer(fire: next.addingTimeInterval(0.05), interval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.windowOpen { self.clockText = Self.clockString() }
                self.pushBinds()
            }
        }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        clockTimer = t
    }

    // MARK: Meeting mode (§5)

    var desiredPin: String? {
        let s = store.doc.settings
        // MeetingMonitor leaves meetingProfileId nil when only the mic is busy and no
        // meeting tab/app was identified, so pin only on a positive identification.
        guard s.autoMeeting, meeting.inMeeting, let id = meeting.meetingProfileId else { return nil }
        // A disabled profile isn't on the pad, so there is nothing to pin.
        if store.profile(id: id)?.enabled == false { return nil }
        return id
    }

    func updatePin(force: Bool = false) {
        guard link.connected else { return }
        let want = desiredPin
        if !force, case .some(let sent) = lastSentPin, sent == want { return }
        if let want { link.pin(want) } else { link.unpin() }
        lastSentPin = .some(want)
    }

    // MARK: RUN (host actions)

    /// Host action last done through the keyboard fallback (no extension), for its toast.
    private var lastFallbackAction: String?

    private func run(_ action: Action, raw: String) {
        // The pad sends the action itself, so a board that isn't ours, or a pad whose drive
        // was edited on another computer, could ask for any command. Script actions only run
        // when the same command is in this Mac's own profiles.
        let known = Self.scriptActions(in: store.doc)
        if let bad = Self.scriptActions(in: action).first(where: { !known.contains(ScriptAction(action: $0.0, arg: $0.1)) }) {
            link.append(.error, "RUN refused: \(bad.0) action isn't in this Mac's profiles")
            link.toast("REFUSED")
            return
        }
        Task { @MainActor in
            let err = await execute(action)
            if let err {
                lastRunResult = "Failed: \(err)"
                link.append(.error, "RUN failed: \(err)")
                link.toast(err == MeetingBridge.noCallError ? "NO CALL"
                           : err == MeetingTabControl.needsExtensionError ? "NEED EXT"
                           : err.hasPrefix("allow Screen Recording") ? "ALLOW REC" : "FAILED")
            } else {
                lastRunResult = "OK: \(raw)"
                if case .host(let name, _) = action, let t = resultToast(name) { link.toast(t) }
            }
        }
    }

    /// Host actions that run code ("shell", "applescript"), as (action, arg) pairs.
    static let scriptHostActions: Set<String> = ["shell", "applescript"]
    struct ScriptAction: Hashable { let action: String; let arg: String }

    static func scriptActions(in a: Action?) -> [(String, String)] {
        switch a {
        case .host(let h, let arg)? where scriptHostActions.contains(h): return [(h, arg ?? "")]
        case .multi(let steps, _)?: return steps.flatMap { scriptActions(in: $0) }
        default: return []
        }
    }

    static func scriptActions(in doc: ProfilesDoc) -> Set<ScriptAction> {
        var out = Set<ScriptAction>()
        func add(_ a: Action?) { for (h, arg) in scriptActions(in: a) { out.insert(ScriptAction(action: h, arg: arg)) } }
        for p in doc.profiles {
            add(p.onEnter)
            add(p.knob.turn.left); add(p.knob.turn.right); add(p.knob.turn.fastLeft); add(p.knob.turn.fastRight)
            add(p.knob.press); add(p.knob.doublePress)
            for k in p.keys { add(k.tap); add(k.double); add(k.hold?.left); add(k.hold?.right) }
        }
        return out
    }

    /// Toast confirming the new state after a mic/meeting host action (the pad already showed
    /// the key's own toast on press; this replaces it with the outcome).
    func resultToast(_ hostAction: String) -> String? {
        if lastFallbackAction == hostAction {
            // Typed the site's shortcut; without the extension the new state is unknown,
            // except the camera, which the Mac reports.
            switch hostAction {
            case "mic_toggle": return "MIC TOGGLE"
            case "meeting_hand": return "HAND"
            case "meeting_leave": return "LEFT CALL"
            default: return nil
            }
        }
        switch hostAction {
        case "mic_toggle", "mic_mute", "mic_unmute":
            return meeting.effectiveMicMuted ? "MUTED" : "MIC ON"
        case "meeting_cam":
            return meeting.camOn.map { $0 ? "CAM ON" : "CAM OFF" }
        case "meeting_hand":
            return meeting.handUp.map { $0 ? "HAND UP" : "HAND DOWN" }
        case "meeting_leave":
            return "LEFT CALL"
        case "meeting_screenshot":
            return "SAVED"
        default:
            return nil
        }
    }

    /// Runs a host action from the app UI (menu bar buttons), with the same feedback as RUN.
    func runHost(_ name: String) {
        run(.host(name, arg: nil), raw: "{\"action\":\"\(name)\",\"type\":\"host\"}")
    }

    /// Executes host actions (and host steps of a multi). Returns an error message.
    func execute(_ action: Action) async -> String? {
        switch action {
        case .host(let name, let arg):
            // No extension call: drive the Meet/Zoom tab with its own shortcut, typed by the
            // pad (spec §8). Only with no meeting tab does mic_toggle fall back to the system mic.
            if bridge.activeCall == nil, MeetingTabControl.handles(name) {
                let err = await MeetingTabControl.perform(name) { [weak self] chord in
                    self?.link.send("KEYS " + chord.joined(separator: " "))
                }
                if err == nil { lastFallbackAction = name; return nil }
                // mic_toggle falls back to the system mic (no tab, or a browser we can't drive).
                let micFallback = name == "mic_toggle" &&
                    (err == MeetingBridge.noCallError || err == MeetingTabControl.needsExtensionError)
                if !micFallback { return err }
            }
            lastFallbackAction = nil
            return await HostActionRunner.run(action: name, arg: arg, meeting: meeting)
        case .multi(let steps, let delay):
            for (i, s) in steps.enumerated() {
                if i > 0, let d = delay, d > 0 { try? await Task.sleep(nanoseconds: UInt64(min(d, 10_000)) * 1_000_000) }   // capped: a huge value would overflow
                if let e = await execute(s) { return e }
            }
            return nil
        case .none:
            return nil
        default:
            link.append(.info, "RUN ignored (device-side action)")
            return nil
        }
    }

    // MARK: Sync

    var canSync: Bool { sync.reachable && !store.hasErrors }

    func syncNow() {
        autoSyncWork?.cancel(); autoSyncWork = nil
        defer { updateSyncStatus() }
        if store.dirty { store.saveNow() }
        guard !store.hasErrors else {
            lastSyncError = "Fix the errors in your profiles before syncing."
            return
        }
        do {
            let whereTo = try sync.sync(doc: store.doc)
            lastSyncError = nil
            pendingSync = false
            deviceProfiles = .same
            link.append(.info, "Synced to \(whereTo)")
        } catch {
            lastSyncError = error.localizedDescription
            link.append(.error, "Sync failed: \(error.localizedDescription)")
        }
    }

    private func afterSave() {
        sync.refresh(doc: store.doc)
        if sync.state == .inSync { pendingSync = false }
        updateSyncStatus()
    }

    /// A profile or setting changed: remember it and restart the debounce.
    private func noteEdit() {
        pendingSync = true
        if lastSyncError != nil { lastSyncError = nil }
        scheduleAutoSync()
        updateSyncStatus()
    }

    private func scheduleAutoSync(after delay: TimeInterval? = nil) {
        autoSyncWork?.cancel(); autoSyncWork = nil
        guard autoSync else { return }
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.autoSyncWork = nil
                self?.autoSyncFire()
            }
        }
        autoSyncWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + (delay ?? autoSyncDelay), execute: w)
    }

    /// Debounce elapsed: write the pad unless something stops it (the reason shows in syncStatus).
    private func autoSyncFire() {
        defer { updateSyncStatus() }
        guard autoSync else { return }
        if store.dirty { store.saveNow() }
        guard !store.hasErrors else { return }                    // "Fix N problems to sync"
        if case .differs = deviceProfiles { return }              // the user picks Import or Send
        sync.refresh(doc: store.doc)
        guard sync.reachable else { return }                 // synced when the pad appears
        if sync.state == .inSync { pendingSync = false; return }
        syncNow()
    }

    /// The pad's drive mounted or the pad said hello: send edits made while it was away,
    /// otherwise compare its copy with ours (§7: may auto-import, or ask).
    func padAppeared() {
        sync.refresh(doc: store.doc)
        defer { updateSyncStatus() }
        if autoSync, pendingSync, sync.reachable {
            // Our edits win (the Mac copy is the source of truth); never import over them.
            if !store.hasErrors { syncNow() }
            return
        }
        checkDeviceProfiles()
        if autoSync, sync.reachable, !store.hasErrors, sync.state == .missing { syncNow() }
    }

    func updateSyncStatus() {
        let s = computeSyncStatus()
        if s != syncStatus { syncStatus = s }
    }

    func computeSyncStatus() -> SyncStatus {
        if case .differs = deviceProfiles { return .conflict }
        let errs = store.errors.count
        if errs > 0, pendingSync || sync.state != .inSync { return .blocked(errs) }
        guard sync.reachable else {
            if pendingSync { return autoSync ? .waitingForPad(padOnline: link.connected) : .noPad(padOnline: link.connected) }
            return .noPad(padOnline: link.connected)
        }
        if let e = lastSyncError { return .failed(e) }
        if autoSync, autoSyncWork != nil || sync.syncing || store.dirty { return .syncing }
        switch sync.state {
        case .inSync: return .synced
        case .differs, .missing: return autoSync && pendingSync ? .syncing : .notSynced
        case .noDrive: return .noPad(padOnline: link.connected)
        case .error(let e): return .failed(e)
        }
    }

    // MARK: Device → app profiles (§7)

    /// Hash of the pad copy (enabled profiles only), i.e. of what a pad would hold for `doc`.
    static func hash(_ doc: ProfilesDoc) -> String? {
        guard let d = try? ProfileCoding.compact(doc.padDoc) else { return nil }
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
    }

    static func sameContent(_ a: ProfilesDoc, _ b: ProfilesDoc) -> Bool {
        guard let x = try? ProfileCoding.compact(a), let y = try? ProfileCoding.compact(b) else { return false }
        return x == y
    }

    /// The pads' view of two docs is the same: settings + enabled profiles in order.
    static func samePadContent(_ a: ProfilesDoc, _ b: ProfilesDoc) -> Bool { sameContent(a.padDoc, b.padDoc) }

    /// "Import from Pad" without losing the Mac's disabled profiles: the pad's settings and
    /// profiles (all enabled; a stray disabled one in the pad file is dropped, as the firmware
    /// ignores it) replace the enabled ones here. Each disabled local profile is kept, after the
    /// profile it followed here when that one survives (else at the front), unless the pad has
    /// a profile with the same id, which wins.
    static func mergeDeviceImport(local: ProfilesDoc, device: ProfilesDoc) -> ProfilesDoc {
        var out = device.padDoc
        var ids = Set(out.profiles.map(\.id))
        var anchor: String? = nil          // id of the last local profile that is in `out`
        for p in local.profiles {
            if !p.enabled, !ids.contains(p.id) {
                let at = anchor.flatMap { a in out.profiles.firstIndex { $0.id == a }.map { $0 + 1 } } ?? 0
                out.profiles.insert(p, at: at)
                ids.insert(p.id)
                anchor = p.id
            } else if ids.contains(p.id) {
                anchor = p.id
            }
        }
        return out
    }

    /// Records the bundled default's hash, so a device that still holds an OLDER app default
    /// isn't auto-imported over a newer one after an app update.
    private func rememberBundledDefault() {
        guard let h = Self.hash(ProfileStore.bundledDefault()) else { return }
        var seen = defaults.stringArray(forKey: Self.seenDefaultsKey) ?? []
        if !seen.contains(h) { seen.append(h); defaults.set(seen, forKey: Self.seenDefaultsKey) }
    }

    /// Local profiles were never edited: same as the bundled default (bytes or content).
    var localIsDefault: Bool {
        if Self.sameContent(store.doc, ProfileStore.bundledDefault()) { return true }
        if let u = ProfileStore.bundledDefaultURL(), let a = try? Data(contentsOf: u),
           let b = try? Data(contentsOf: store.fileURL), a == b, !store.dirty { return true }
        return false
    }

    /// Compares the drive's profiles.json with ours; auto-imports it if ours were never edited.
    func checkDeviceProfiles() {
        switch sync.readDeviceDoc() {
        case nil:
            deviceProfiles = .unknown
        case .failure(let e):
            deviceProfiles = .unreadable("Device profiles.json can't be read: \(e.localizedDescription)")
            link.append(.error, "Device profiles.json can't be read: \(e.localizedDescription)")
        case .success(let dev):
            if Self.samePadContent(dev, store.doc) { deviceProfiles = .same; return }
            let olderAppDefault = Self.hash(dev).map { (defaults.stringArray(forKey: Self.seenDefaultsKey) ?? []).contains($0) } ?? false
            if localIsDefault && !olderAppDefault && !Validator.validate(dev).contains(where: { $0.severity == .error }) {
                importDeviceProfiles(dev, backup: false)
                lastImportNote = "Imported the pad's profiles (the Mac copy was unedited)."
                link.append(.info, "Imported profiles from the device (local copy was the unedited default)")
            } else {
                deviceProfiles = .differs(dev)
            }
        }
        sync.refresh(doc: store.doc)
    }

    /// Replaces the local enabled profiles and settings with the device copy, keeping the Mac's
    /// disabled profiles (see `mergeDeviceImport`; backup of the old file next to it).
    func importDeviceProfiles(_ dev: ProfilesDoc? = nil, backup: Bool = true) {
        let device: ProfilesDoc
        if let dev { device = dev } else if case .differs(let d) = deviceProfiles { device = d } else { return }
        if backup, FileManager.default.fileExists(atPath: store.fileURL.path) {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let b = store.fileURL.deletingLastPathComponent()
                .appendingPathComponent("profiles.backup-\(f.string(from: Date())).json")
            do {
                if store.dirty { store.saveNow() }
                try FileManager.default.copyItem(at: store.fileURL, to: b)
                link.append(.info, "Backed up local profiles to \(b.lastPathComponent)")
                lastImportNote = "Imported from the pad. Previous profiles saved as \(b.lastPathComponent)."
            } catch {
                lastSyncError = "Backup failed, not importing: \(error.localizedDescription)"
                return
            }
        }
        store.doc = Self.mergeDeviceImport(local: store.doc, device: device)
        store.saveNow()
        deviceProfiles = .same
        sync.refresh(doc: store.doc)
    }

    /// "Send to device": overwrite the pad's copy with ours.
    func sendProfilesToDevice() {
        syncNow()
        checkDeviceProfiles()
    }

    func restoreDefaults() {
        store.restoreDefaults()
        store.saveNow()
    }

    // MARK: Convenience for views

    var currentDeviceProfile: Profile? { link.currentProfileId.flatMap { store.profile(id: $0) } }
}
