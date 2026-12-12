// Meeting detection (spec §5): mic/camera "running somewhere" -> debounced inMeeting,
// meeting profile from browser tab URLs, and system-level mic mute.
import AppKit
import Combine
import CoreAudio
import CoreMediaIO
import Foundation

@MainActor
final class MeetingMonitorImpl {
    static let onDelay: TimeInterval = 3
    static let offDelay: TimeInterval = 8
    static let urlRecheck: TimeInterval = 10
    /// Process-capture poll while the mic device is running (see refreshCapture()).
    static let pollInterval: TimeInterval = 1
    /// Same poll while an extension is connected (the heuristic isn't used then; this only
    /// keeps micInUse roughly current for the UI and for a later disconnect).
    static let slowPollInterval: TimeInterval = 5
    /// CoreAudio/CMIO listener bursts (device switch, several elements changing) collapse into
    /// at most one refresh per interval.
    static let coalesce: TimeInterval = 0.1
    static let savedVolumeKeyPrefix = "CutPadSavedInputVolume."

    private weak var monitor: MeetingMonitor?
    private var started = false

    // CoreAudio listeners
    private typealias AudioListener = (obj: AudioObjectID, addr: AudioObjectPropertyAddress,
                                       block: AudioObjectPropertyListenerBlock)
    private var systemAudioListeners: [AudioListener] = []
    private var deviceAudioListeners: [AudioListener] = []
    private var inputDevice: AudioDeviceID?

    // CoreMediaIO listeners
    private typealias CameraListener = (obj: CMIOObjectID, addr: CMIOObjectPropertyAddress,
                                        block: CMIOObjectPropertyListenerBlock)
    private var systemCameraListeners: [CameraListener] = []
    private var deviceCameraListeners: [CameraListener] = []
    private var cameraIds: [CMIOObjectID] = []

    private var pollTimer: Timer?
    private var pollTimerInterval: TimeInterval = 0
    private var urlTimer: Timer?
    /// Default input device is running somewhere (from its listener).
    private var micDeviceRunning = false
    private let capture = CaptureScanner()
    private var onWork: DispatchWorkItem?
    private var offWork: DispatchWorkItem?
    private var resolving = false
    private var refreshPending = false
    private var lastRefresh = Date.distantPast
    private var mutePending = false
    /// Displays asleep / session locked: nobody is in a meeting at this Mac, so the capture
    /// poll pauses (listeners keep running; see updatePollTimer()).
    private var screensAsleep = false
    private var screenLocked = false
    private var sleepObservers: [(NotificationCenter, NSObjectProtocol)] = []

    // Heuristic (§5) result, published only while no bridge client is connected.
    private var hInMeeting = false
    private var hProfileId: String?
    private var hHost: String?
    private var bridgeSub: AnyCancellable?
    private var hadBridgeClients = false

    /// How the last successful mute was done: "mute" (kAudioDevicePropertyMute) or "volume".
    private(set) var lastMuteMethod: String?

    // MARK: lifecycle

    func start(_ m: MeetingMonitor) {
        monitor = m
        guard !started else { return }
        started = true
        attachSystemListeners()
        observeScreenSleep()
        refresh()
    }

    func stop(_ m: MeetingMonitor) {
        guard started else { return }
        started = false
        pollTimer?.invalidate(); pollTimer = nil; pollTimerInterval = 0
        micDeviceRunning = false
        onWork?.cancel(); onWork = nil
        offWork?.cancel(); offWork = nil
        stopUrlTimer()
        for (c, o) in sleepObservers { c.removeObserver(o) }
        sleepObservers = []
        screensAsleep = false; screenLocked = false
        capture.listTracked = false
        removeAudio(&deviceAudioListeners)
        removeAudio(&systemAudioListeners)
        removeCamera(&deviceCameraListeners)
        removeCamera(&systemCameraListeners)
        inputDevice = nil
        cameraIds = []
        set(\.micInUse, false, on: m)
        set(\.cameraInUse, false, on: m)
        hInMeeting = false; hProfileId = nil; hHost = nil
        publish(m)
    }

    func injectCamera(_ on: Bool, _ m: MeetingMonitor) {
        guard !started else { return }
        set(\.cameraInUse, on, on: m)
    }

    // MARK: bridge (§6)

    func attach(_ b: MeetingBridge, _ m: MeetingMonitor) {
        monitor = m
        m.bridge = b
        bridgeSub = b.didChange.sink { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let m = self.monitor else { return }
                let has = !(m.bridge?.clients.isEmpty ?? true)
                // Extension went away during a heuristic meeting: identify it from tabs again.
                if self.hadBridgeClients && !has && self.hInMeeting { self.resolveMeeting() }
                let changed = self.hadBridgeClients != has
                self.hadBridgeClients = has
                self.publish(m)
                if changed {
                    // Heuristic back in charge: bring micInUse up to date right away.
                    if !has { self.refreshCapture() }
                    self.updatePollTimer()
                    self.updateUrlTimer()
                }
            }
        }
        publish(m)
    }

    /// Profile for a bridge call: settings.meetingUrls entry for the site's host, else meetingDefault.
    nonisolated static func profile(forSite host: String?, meetingUrls: [String: String], meetingDefault: String) -> String {
        if let host, let u = URL(string: "https://\(host)/"), let hit = match(urls: [u], meetingUrls: meetingUrls) {
            return hit.profile
        }
        return meetingDefault
    }

    /// Combines the bridge call (preferred) and the heuristic into the published state.
    func publish(_ m: MeetingMonitor) {
        if let b = m.bridge, let call = b.activeCall {
            set(\.inMeeting, true, on: m)
            set(\.meetingProfileId, Self.profile(forSite: call.siteHost, meetingUrls: m.meetingUrls,
                                                  meetingDefault: m.meetingDefault), on: m)
            set(\.meetingHost, call.siteHost ?? call.site, on: m)
            set(\.meetingViaBridge, true, on: m)
            set(\.siteMicMuted, call.micOn.map { !$0 }, on: m)
            set(\.camOn, call.camOn, on: m)
            set(\.handUp, call.handUp, on: m)
            return
        }
        set(\.meetingViaBridge, false, on: m)
        set(\.siteMicMuted, nil, on: m)
        set(\.camOn, nil, on: m)
        set(\.handUp, nil, on: m)
        if let b = m.bridge, !b.clients.isEmpty {
            // Extension connected but no call: trust it, ignore mic/camera use.
            set(\.inMeeting, false, on: m)
            set(\.meetingProfileId, nil, on: m)
            set(\.meetingHost, nil, on: m)
        } else {
            set(\.inMeeting, hInMeeting, on: m)
            set(\.meetingProfileId, hInMeeting ? hProfileId : nil, on: m)
            set(\.meetingHost, hInMeeting ? hHost : nil, on: m)
        }
    }

    // MARK: listeners

    private func onMain(_ f: @escaping @MainActor (MeetingMonitorImpl) -> Void) -> () -> Void {
        { [weak self] in
            if Thread.isMainThread {
                MainActor.assumeIsolated { if let self { f(self) } }
            } else {
                DispatchQueue.main.async { MainActor.assumeIsolated { if let self { f(self) } } }
            }
        }
    }

    private func attachSystemListeners() {
        let fire = onMain { $0.scheduleRefresh() }
        let defAddr = AudioInput.addr(kAudioHardwarePropertyDefaultInputDevice)
        addAudio(AudioInput.system, defAddr, &systemAudioListeners) { _, _ in fire() }

        let devsAddr = CameraDevices.devicesAddr
        addCamera(CameraDevices.system, devsAddr, &systemCameraListeners) { _, _ in fire() }

        // Audio process objects come and go: the scanner re-reads its cached list only then.
        let procs = AudioInput.addr(kAudioHardwarePropertyProcessObjectList)
        let before = systemAudioListeners.count
        let invalidate = onMain { $0.capture.invalidate() }
        addAudio(AudioInput.system, procs, &systemAudioListeners) { _, _ in invalidate() }
        capture.listTracked = systemAudioListeners.count > before
    }

    private func observeScreenSleep() {
        let ws = NSWorkspace.shared.notificationCenter
        let dn = DistributedNotificationCenter.default()
        let pairs: [(NotificationCenter, String, lock: Bool, on: Bool)] = [
            (ws, NSWorkspace.screensDidSleepNotification.rawValue, false, true),
            (ws, NSWorkspace.screensDidWakeNotification.rawValue, false, false),
            (dn, "com.apple.screenIsLocked", true, true),
            (dn, "com.apple.screenIsUnlocked", true, false),
        ]
        for (center, name, lock, on) in pairs {
            let o = center.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setIdle(lock: lock, on) }
            }
            sleepObservers.append((center, o))
        }
    }

    private func setIdle(lock: Bool, _ v: Bool) {
        guard started, (lock ? screenLocked : screensAsleep) != v else { return }
        if lock { screenLocked = v } else { screensAsleep = v }
        // Back at the Mac: catch up on whatever changed while the poll was paused.
        if !screensAsleep && !screenLocked { refreshCapture() }
        updatePollTimer()
    }

    private func addAudio(_ obj: AudioObjectID, _ a: AudioObjectPropertyAddress,
                          _ list: inout [AudioListener],
                          _ block: @escaping AudioObjectPropertyListenerBlock) {
        var a = a
        guard AudioObjectHasProperty(obj, &a) else { return }
        if AudioObjectAddPropertyListenerBlock(obj, &a, DispatchQueue.main, block) == noErr {
            list.append((obj, a, block))
        }
    }

    private func removeAudio(_ list: inout [AudioListener]) {
        for l in list {
            var a = l.addr
            AudioObjectRemovePropertyListenerBlock(l.obj, &a, DispatchQueue.main, l.block)
        }
        list = []
    }

    private func addCamera(_ obj: CMIOObjectID, _ a: CMIOObjectPropertyAddress,
                           _ list: inout [CameraListener],
                           _ block: @escaping CMIOObjectPropertyListenerBlock) {
        var a = a
        guard CMIOObjectHasProperty(obj, &a) else { return }
        if CMIOObjectAddPropertyListenerBlock(obj, &a, DispatchQueue.main, block) == noErr {
            list.append((obj, a, block))
        }
    }

    private func removeCamera(_ list: inout [CameraListener]) {
        for l in list {
            var a = l.addr
            CMIOObjectRemovePropertyListenerBlock(l.obj, &a, DispatchQueue.main, l.block)
        }
        list = []
    }

    private func attachInputDevice(_ dev: AudioDeviceID?) {
        removeAudio(&deviceAudioListeners)
        inputDevice = dev
        guard let dev else { return }
        let fire = onMain { $0.scheduleRefresh() }
        addAudio(dev, AudioInput.addr(kAudioDevicePropertyDeviceIsRunningSomewhere), &deviceAudioListeners) { _, _ in fire() }
        // Volume/mute only change micMuted: no need for a device/camera/capture rescan.
        let muteFire = onMain { $0.scheduleMuteRead() }
        for a in AudioInput.muteAddrs() + AudioInput.volumeAddrs() {
            addAudio(dev, a, &deviceAudioListeners) { _, _ in muteFire() }
        }
    }

    private func attachCameras(_ ids: [CMIOObjectID]) {
        removeCamera(&deviceCameraListeners)
        cameraIds = ids
        let fire = onMain { $0.scheduleRefresh() }
        for id in ids { addCamera(id, CameraDevices.runningAddr, &deviceCameraListeners) { _, _ in fire() } }
    }

    // MARK: state

    private func set<T: Equatable>(_ kp: ReferenceWritableKeyPath<MeetingMonitor, T>, _ v: T,
                                   on m: MeetingMonitor) {
        if m[keyPath: kp] != v { m[keyPath: kp] = v }
    }

    /// Listener entry point: at most one refresh() per `coalesce` (cf. OutputVolumeMonitor.scheduleRead).
    private func scheduleRefresh() {
        guard started, !refreshPending else { return }
        let wait = max(0, Self.coalesce - Date().timeIntervalSince(lastRefresh))
        if wait == 0 { refresh(); return }
        refreshPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated { self?.refreshPending = false; self?.refresh() }
        }
    }

    private func scheduleMuteRead() {
        guard started, !mutePending else { return }
        mutePending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.coalesce) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.mutePending = false
                guard self.started, let m = self.monitor else { return }
                self.set(\.micMuted, self.inputDevice.map(AudioInput.isMuted) ?? false, on: m)
            }
        }
    }

    func refresh() {
        guard started, let m = monitor else { return }
        lastRefresh = Date()
        let dev = AudioInput.defaultInputDevice()
        if dev != inputDevice { attachInputDevice(dev) }
        let cams = CameraDevices.devices()
        if cams != cameraIds { attachCameras(cams) }

        micDeviceRunning = dev.map(AudioInput.isRunningSomewhere) ?? false
        set(\.cameraInUse, cams.contains { CameraDevices.isRunningSomewhere($0) }, on: m)
        set(\.micMuted, dev.map(AudioInput.isMuted) ?? false, on: m)
        refreshCapture()
        updatePollTimer()
    }

    /// micInUse = the input device runs AND a browser/meeting app is capturing (see
    /// AudioInput.meetingCapturePrefixes). Device/camera/mute changes all arrive through
    /// listeners, but CoreAudio doesn't notify when one more process starts capturing from an
    /// input that is already running (e.g. when another app keeps the mic open all day), so
    /// that part is polled, and only while the input device is running.
    private func refreshCapture() {
        guard started, let m = monitor else { return }
        set(\.micInUse, micDeviceRunning && capture.meetingAppCapturing(), on: m)
        updateDebounce(m)
    }

    private func updatePollTimer() {
        let idle = screensAsleep || screenLocked
        let want: TimeInterval = !micDeviceRunning || !started || idle ? 0
            : (hadBridgeClients ? Self.slowPollInterval : Self.pollInterval)
        if want == pollTimerInterval { return }
        pollTimer?.invalidate(); pollTimer = nil
        pollTimerInterval = want
        guard want > 0 else { return }
        let t = Timer(timeInterval: want, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshCapture() }
        }
        t.tolerance = want / 4
        RunLoop.main.add(t, forMode: .common)
        pollTimer = t
    }

    private func updateDebounce(_ m: MeetingMonitor) {
        let inUse = m.micInUse || m.cameraInUse
        if inUse {
            offWork?.cancel(); offWork = nil
            if !hInMeeting && onWork == nil {
                onWork = schedule(Self.onDelay) { me in
                    me.onWork = nil
                    guard let m = me.monitor, m.micInUse || m.cameraInUse else { return }
                    me.meetingStarted(m)
                }
            }
        } else {
            onWork?.cancel(); onWork = nil
            if hInMeeting && offWork == nil {
                offWork = schedule(Self.offDelay) { me in
                    me.offWork = nil
                    guard let m = me.monitor, !(m.micInUse || m.cameraInUse) else { return }
                    me.meetingEnded(m)
                }
            }
        }
    }

    private func schedule(_ delay: TimeInterval,
                          _ f: @escaping @MainActor (MeetingMonitorImpl) -> Void) -> DispatchWorkItem {
        let w = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { if let self { f(self) } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: w)
        return w
    }

    private func meetingStarted(_ m: MeetingMonitor) {
        hInMeeting = true
        publish(m)
        resolveMeeting()
        updateUrlTimer()
    }

    /// The 10 s tab re-check runs only during a heuristic meeting with no extension connected
    /// (resolveMeeting() skips AppleScript while one is).
    private func updateUrlTimer() {
        let want = started && hInMeeting && !hadBridgeClients
        if want == (urlTimer != nil) { return }
        stopUrlTimer()
        guard want else { return }
        let t = Timer(timeInterval: Self.urlRecheck, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.resolveMeeting() }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        urlTimer = t
    }

    private func meetingEnded(_ m: MeetingMonitor) {
        stopUrlTimer()
        hInMeeting = false; hProfileId = nil; hHost = nil
        publish(m)
    }

    private func stopUrlTimer() { urlTimer?.invalidate(); urlTimer = nil }

    private func resolveMeeting() {
        guard let m = monitor, hInMeeting, !resolving else { return }
        // The extension knows better (and AppleScript prompts are annoying): skip while connected.
        if let b = m.bridge, !b.clients.isEmpty { return }
        resolving = true
        Task { @MainActor in
            let urls = await BrowserTabs.openTabURLs()
            self.resolving = false
            guard let m = self.monitor, self.hInMeeting else { return }
            let hit = Self.match(urls: urls, meetingUrls: m.meetingUrls)
            // Some apps (e.g. voice-note apps) keep the microphone open all the time, so mic use
            // alone is not a meeting. Meetings are Meet/Zoom in a browser: require a
            // matching tab, or the camera being on (then use the default profile).
            let fallback: String? = m.cameraInUse ? m.meetingDefault : nil
            self.hProfileId = hit?.profile ?? fallback
            self.hHost = hit?.host
            self.publish(m)
        }
    }

    /// First tab whose host equals or ends with ".<key>" of meetingUrls (longest key wins).
    /// Tabs with a real path (an actual call, e.g. meet.google.com/abc-defg-hij) are preferred
    /// over bare landing pages.
    nonisolated static func match(urls: [URL], meetingUrls: [String: String]) -> (host: String, profile: String)? {
        let keys = meetingUrls.keys.sorted { $0.count > $1.count }
        func hit(_ u: URL) -> (String, String)? {
            guard let host = u.host?.lowercased() else { return nil }
            for k in keys {
                let key = k.lowercased()
                if host == key || host.hasSuffix("." + key) { return (host, meetingUrls[k]!) }
            }
            return nil
        }
        for u in urls where u.path.count > 1 { if let h = hit(u) { return h } }
        for u in urls { if let h = hit(u) { return h } }
        return nil
    }

    // MARK: mute

    /// Mute/unmute the default input device. Returns nil on success, else a short error.
    @discardableResult
    func setMicMuted(_ muted: Bool, _ m: MeetingMonitor) -> String? {
        guard let dev = AudioInput.defaultInputDevice() else { return "no input device" }
        let err = muted ? mute(dev) : unmute(dev)
        set(\.micMuted, AudioInput.isMuted(dev), on: m)
        return err
    }

    /// Current real mute state of the default input device.
    func currentMuted() -> Bool {
        AudioInput.defaultInputDevice().map(AudioInput.isMuted) ?? false
    }

    private func volumeKey(_ dev: AudioDeviceID) -> String {
        Self.savedVolumeKeyPrefix + (AudioInput.uid(dev) ?? "dev\(dev)")
    }

    private func mute(_ dev: AudioDeviceID) -> String? {
        if AudioInput.canSetMuteFlag(dev), AudioInput.setMuteFlag(dev, true), AudioInput.readMute(dev) == true {
            lastMuteMethod = "mute"
            return nil
        }
        guard AudioInput.canSetVolume(dev) else { return "input device can't be muted" }
        if let v = AudioInput.readVolume(dev), v.isFinite, v > 0.0001 {
            UserDefaults.standard.set(Double(min(v, 1)), forKey: volumeKey(dev))
        }
        guard AudioInput.setVolume(dev, 0) else { return "couldn't set input volume" }
        lastMuteMethod = "volume"
        return nil
    }

    private func unmute(_ dev: AudioDeviceID) -> String? {
        if AudioInput.readMute(dev) == true { _ = AudioInput.setMuteFlag(dev, false) }
        let key = volumeKey(dev)
        // Defaults are user-editable: only a sane saved level is restored.
        let saved = (UserDefaults.standard.object(forKey: key) as? Double).flatMap { $0.isFinite && $0 > 0 && $0 <= 1 ? $0 : nil }
        if let v = AudioInput.readVolume(dev), v <= 0.0001, AudioInput.canSetVolume(dev) {
            _ = AudioInput.setVolume(dev, Float32(saved ?? 0.75))
        }
        UserDefaults.standard.removeObject(forKey: key)
        return AudioInput.isMuted(dev) ? "couldn't unmute input device" : nil
    }
}
