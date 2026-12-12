// Serial link to the pad: connect/reconnect, HELLO, APP heartbeat, line protocol
// (spec/SPEC.md §3). Higher-level behaviour (binds, meeting pin, RUN) lives in AppModel.
import AppKit
import Combine
import Foundation
import IOKit
import IOKit.serial

enum DeviceEvent: Equatable {
    case key(Int, down: Bool)
    case knobTurn(Int)
    case knobPress(down: Bool)
}

struct LogEntry: Identifiable, Hashable {
    enum Kind: UInt8, Hashable { case rx, tx, info, error }
    let id: Int
    let date: Date
    let kind: Kind
    let text: String
}

/// Device console (ring buffer of recent traffic). Separate from DeviceLink so appending
/// a line only re-renders the console view, never the menu bar item or other views.
@MainActor
final class DeviceConsole: ObservableObject {
    static let limit = 300
    @Published private(set) var entries: [LogEntry] = []
    @Published private(set) var recentEvents: [String] = []
    private var nextId = 0

    func append(_ kind: LogEntry.Kind, _ text: String) {
        nextId += 1
        // Build the new array, then assign once: one change notification per line, not two.
        var e = entries
        if e.count >= Self.limit { e.removeFirst(e.count - Self.limit + 1) }
        e.append(LogEntry(id: nextId, date: Date(), kind: kind, text: text))
        entries = e
    }

    func noteEvent(_ s: String) {
        var r = recentEvents
        if r.count >= 20 { r.removeFirst(r.count - 19) }
        r.append(s)
        recentEvents = r
    }

    func clear() { entries.removeAll() }
}

/// Just the connection flag, for the menu bar icon (redrawing a status item is costly).
@MainActor
final class LinkBadge: ObservableObject {
    @Published var connected = false
}

/// Live key/knob state from `EV` lines (changes many times a second while the knob spins),
/// observed only by the editor's device mockup.
@MainActor
final class LiveInput: ObservableObject {
    @Published var pressedKeys: Set<Int> = []
    @Published var knobDown = false
    @Published var knobPosition = 0
}

@MainActor
final class DeviceLink: ObservableObject {
    // Connection
    @Published private(set) var portOpen = false
    /// True once the device answered HELLO with `CUTPAD ...`.
    @Published private(set) var connected = false { didSet { if badge.connected != connected { badge.connected = connected } } }
    @Published private(set) var portPath: String?
    @Published private(set) var protocolVersion: String?
    @Published private(set) var firmwareVersion: String?
    @Published private(set) var deviceProfileCount: Int?
    // State reported by the device
    @Published private(set) var currentProfileId: String?
    @Published private(set) var currentProfileName: String?
    @Published private(set) var lastError: String?
    /// The pad's screen is asleep (screensaver or off), from `SLEEP 1|0`.
    @Published private(set) var padAsleep = false
    /// The pad takes profiles over this port (`FS` in its hello: its drive is hidden, §3).
    @Published private(set) var fileTransfer = false
    /// High-frequency state lives in sub-objects so that knob spins and log lines don't
    /// invalidate views observing the link (menu bar item, menu, sidebar).
    let console = DeviceConsole()
    let badge = LinkBadge()
    let live = LiveInput()
    var pressedKeys: Set<Int> { live.pressedKeys }
    var knobDown: Bool { live.knobDown }
    var knobPosition: Int { live.knobPosition }
    var recentEvents: [String] { console.recentEvents }
    var log: [LogEntry] { console.entries }
    /// CUTPAD_DEBUG=1 mirrors the device log to stderr.
    static let debugLog = ProcessInfo.processInfo.environment["CUTPAD_DEBUG"] != nil
    // State we told the device
    /// Not @Published: it changes on every app switch and only a debug row shows it (that row
    /// picks up the current value whenever the link's other state redraws it).
    private(set) var frontmostBundleId: String?
    @Published private(set) var pinnedId: String?

    let events = PassthroughSubject<DeviceEvent, Never>()
    var onHello: (() -> Void)?
    var onProfile: ((String) -> Void)?
    var onRun: ((Action, String) -> Void)?
    /// The pad's profiles.json arrived after `GET` (nil: the pad has none).
    var onFile: ((Data?) -> Void)?
    /// A `PUT` finished: nil = written (the pad reloads), else the pad's error.
    var onPut: ((String?) -> Void)?

    static var logLimit: Int { DeviceConsole.limit }
    let portOverride: String?
    let heartbeatInterval: TimeInterval

    /// The open port (nil: closed). Its fd is closed on `writeQueue` once the read source is
    /// cancelled, so a write in progress never sees a closed (or reused) fd number.
    private var port: PortHandle?
    private var isOpen: Bool { port != nil }
    private var reader: DispatchSourceRead?
    /// Every write to the port goes through this queue (keeps order; blocking waits stay off main).
    private let writeQueue = DispatchQueue(label: "cutpad.serial.write", qos: .userInitiated)
    private var rx = Data()
    /// A `GET` reply being received: expected size and CRC-32, bytes so far.
    private var incoming: (size: Int, crc: UInt32, data: Data)?
    /// Largest profiles.json accepted over serial (the pad's own limit is far below this).
    static let maxFileSize = 1 << 20
    private var readBuf = [UInt8](repeating: 0, count: 1024)
    private var started = false
    /// `APP` heartbeat, only while the port is open.
    private var heartbeat: Timer?
    /// Slow fallback scan while disconnected (arrivals are normally caught by `arrivalPort`).
    private var scanTimer: Timer?
    private static let scanInterval: TimeInterval = 30
    /// IOKit serial-port arrival notifications (see watchArrivals).
    private var arrivalPort: IONotificationPortRef?
    private var arrivalIter: io_iterator_t = 0
    private var ticksSinceHello = 0
    private var lastOpenError: String?
    private var workspaceObserver: NSObjectProtocol?
    /// Display sleep/wake and screen lock/unlock observers (see observeHostScreen).
    private var screenObservers: [(NotificationCenter, NSObjectProtocol)] = []
    private var macDisplayAsleep = false
    private var macLocked = false
    /// The Mac's screen is off or locked, so the pad has been told to `SLEEP`.
    private var hostScreenAsleep: Bool { macDisplayAsleep || macLocked }

    /// The `APP` heartbeat: the pad drops back to its default profile after HOST_TIMEOUT (6 s,
    /// firmware/code.py) without host lines, so 4 s plus 1 s tolerance still lands in time.
    init(portOverride: String? = ProcessInfo.processInfo.environment["CUTPAD_PORT"].flatMap { $0.isEmpty ? nil : $0 },
         heartbeatInterval: TimeInterval = 4.0) {
        self.portOverride = portOverride
        self.heartbeatInterval = heartbeatInterval
    }

    // MARK: Lifecycle

    func start() {
        guard !started else { return }
        started = true
        if frontmostBundleId == nil { updateFrontmost(NSWorkspace.shared.frontmostApplication) }
        workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.updateFrontmost(app) }
        }
        observeHostScreen()
        if portOverride == nil { watchArrivals() }
        connectIfNeeded()
        updateTimers()
    }

    /// Heartbeat while open, slow fallback scan while closed, nothing once stopped.
    private func updateTimers() {
        let open = started && isOpen, scanning = started && !isOpen
        if !open { heartbeat?.invalidate(); heartbeat = nil }
        if !scanning { scanTimer?.invalidate(); scanTimer = nil }
        if open, heartbeat == nil {
            heartbeat = repeating(heartbeatInterval, tolerance: min(1, heartbeatInterval / 4)) { $0.tick() }
        }
        if scanning, scanTimer == nil {
            scanTimer = repeating(Self.scanInterval, tolerance: 5) { $0.connectIfNeeded() }
        }
    }

    /// A repeating main-run-loop timer; tolerance lets the OS coalesce it with other wakeups.
    private func repeating(_ interval: TimeInterval, tolerance: TimeInterval,
                           _ f: @escaping @MainActor (DeviceLink) -> Void) -> Timer {
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let self { f(self) } }
        }
        t.tolerance = tolerance
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    /// Calls connectIfNeeded when any serial port appears (IOKit first-match notification on
    /// the main queue), instead of scanning IOKit every few seconds while the pad is away.
    private func watchArrivals() {
        guard arrivalPort == nil, let notify = IONotificationPortCreate(kIOMainPortDefault),
              let match = IOServiceMatching(kIOSerialBSDServiceValue) else { return }
        IONotificationPortSetDispatchQueue(notify, .main)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        var iter: io_iterator_t = 0
        // Consumes `match`. The callback runs on the main queue (set above).
        let kr = IOServiceAddMatchingNotification(notify, kIOFirstMatchNotification, match, { refcon, iter in
            guard let refcon else { return }
            let link = Unmanaged<DeviceLink>.fromOpaque(refcon).takeUnretainedValue()
            MainActor.assumeIsolated { link.portsArrived(iter) }
        }, refcon, &iter)
        guard kr == KERN_SUCCESS else { IONotificationPortDestroy(notify); return }
        arrivalPort = notify
        arrivalIter = iter
        // Draining arms the notification (existing ports are covered by connectIfNeeded in start).
        Self.drain(iter)
    }

    private func unwatchArrivals() {
        if arrivalIter != 0 { IOObjectRelease(arrivalIter); arrivalIter = 0 }
        if let p = arrivalPort { IONotificationPortDestroy(p); arrivalPort = nil }
    }

    private func portsArrived(_ iter: io_iterator_t) {
        let any = Self.drain(iter)
        guard any, started, !isOpen else { return }
        connectIfNeeded()
        // The callout node can lag the registry entry slightly: one quick retry.
        if !isOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                MainActor.assumeIsolated { if let self, self.started { self.connectIfNeeded() } }
            }
        }
    }

    /// Releases every service in `iter` (required to re-arm it); true if there were any.
    @discardableResult
    private static func drain(_ iter: io_iterator_t) -> Bool {
        var any = false
        while case let s = IOIteratorNext(iter), s != 0 { any = true; IOObjectRelease(s) }
        return any
    }

    /// Mirrors the Mac's display sleep and screen lock onto the pad: `SLEEP` when the
    /// displays sleep or the screen locks, `WAKE` once they're awake and unlocked again.
    private func observeHostScreen() {
        guard screenObservers.isEmpty else { return }
        let ws = NSWorkspace.shared.notificationCenter
        let dist = DistributedNotificationCenter.default()
        func watch(_ center: NotificationCenter, _ name: Notification.Name, _ f: @escaping @MainActor (DeviceLink) -> Void) {
            let o = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { if let self { f(self) } }
            }
            screenObservers.append((center, o))
        }
        watch(ws, NSWorkspace.screensDidSleepNotification) { $0.setHostScreen(displayAsleep: true) }
        watch(ws, NSWorkspace.screensDidWakeNotification) { $0.setHostScreen(displayAsleep: false) }
        watch(dist, Notification.Name("com.apple.screenIsLocked")) { $0.setHostScreen(locked: true) }
        watch(dist, Notification.Name("com.apple.screenIsUnlocked")) { $0.setHostScreen(locked: false) }
    }

    /// Internal for tests.
    func setHostScreen(displayAsleep: Bool? = nil, locked: Bool? = nil) {
        let was = hostScreenAsleep
        if let displayAsleep { macDisplayAsleep = displayAsleep }
        if let locked { macLocked = locked }
        guard hostScreenAsleep != was else { return }
        send(hostScreenAsleep ? "SLEEP" : "WAKE")
    }

    func stop() {
        started = false
        unwatchArrivals()
        if let o = workspaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(o) }
        workspaceObserver = nil
        for (c, o) in screenObservers { c.removeObserver(o) }
        screenObservers.removeAll()
        close(reason: "stopped")
        updateTimers()
    }

    private func tick() {
        guard isOpen else { return }
        if let app = frontmostBundleId { send("APP \(app)", quiet: true) }
        if !connected {
            // Re-ask about every 6 s (3 ticks of the old 2 s heartbeat).
            ticksSinceHello += 1
            if Double(ticksSinceHello) * heartbeatInterval >= 6 { ticksSinceHello = 0; send("HELLO") }
        }
    }

    private func updateFrontmost(_ app: NSRunningApplication?) {
        // Ignore ourselves so the pad keeps the profile of the app being edited/used.
        guard let app, app.processIdentifier != getpid(), let id = app.bundleIdentifier else { return }
        guard id != frontmostBundleId else { return }
        frontmostBundleId = id
        if isOpen { send("APP \(id)") }
    }

    /// Mostly for tests: pretend this app is frontmost.
    func setFrontmost(_ bundleId: String) {
        frontmostBundleId = bundleId
        if isOpen { send("APP \(bundleId)") }
    }

    func connectIfNeeded() {
        guard !isOpen else { return }
        guard let path = portOverride ?? SerialPort.findPadPort() else {
            if portPath != nil { portPath = nil }
            return
        }
        switch SerialPort.openRaw(path) {
        case .failure(let e):
            if e.message != lastOpenError { append(.error, e.message) }
            lastOpenError = e.message
        case .success(let f):
            lastOpenError = nil
            let h = PortHandle(fd: f)
            port = h
            rx.removeAll()
            portPath = path
            portOpen = true
            let src = DispatchSource.makeReadSource(fileDescriptor: f, queue: .main)
            src.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.readAvailable() } }
            // The fd is closed only here (runs once, after the source stops using it), and on the
            // write queue so it waits for a write in progress, which sees `closing` and gives up.
            src.setCancelHandler { [writeQueue] in writeQueue.async { Darwin.close(h.fd) } }
            src.resume()
            reader = src
            append(.info, "Opened \(path)")
            ticksSinceHello = 0
            send("HELLO")
            if let app = frontmostBundleId { send("APP \(app)") }
            updateTimers()
        }
    }

    private func close(reason: String) {
        if let h = port {
            h.markClosing()
            append(.info, "Disconnected (\(reason))")
        }
        port = nil
        reader?.cancel(); reader = nil   // its cancel handler closes the fd
        updateTimers()
        if portOpen { portOpen = false }
        if connected { connected = false }
        if !live.pressedKeys.isEmpty { live.pressedKeys = [] }
        if live.knobDown { live.knobDown = false }
        if pinnedId != nil { pinnedId = nil }
        if padAsleep { padAsleep = false }
        if fileTransfer { fileTransfer = false }
        incoming = nil
    }

    // MARK: Sending

    /// Queues one line for the pad (written in order on `writeQueue`; a failure closes the link).
    func send(_ line: String, quiet: Bool = false) {
        guard let h = port else { return }
        let clean = line.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        let bytes = Array((clean + "\n").utf8)
        if !quiet { append(.tx, clean) }
        writeQueue.async { [weak self] in
            let r = Self.writeAll(h, bytes)
            guard r != nil else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.writeFailed(r!, on: h, what: "send") } }
        }
    }

    func selectProfile(_ id: String) { send("PROFILE \(id)") }
    func pin(_ id: String) { send("PIN \(id)"); if isOpen, pinnedId != id { pinnedId = id } }
    func unpin() { send("UNPIN"); if pinnedId != nil { pinnedId = nil } }
    func reload() { send("RELOAD") }
    func toast(_ text: String) { send("TOAST \(text)") }
    func setLabel(_ slot: Slot, _ text: String) { send("LABEL \(slot.wireName) \(text)") }
    func setState(_ slot: Slot, _ on: Bool) { send("STATE \(slot.wireName) \(on ? 1 : 0)") }
    /// §7: `VALUE <0-100|-> <text>`, or bare `VALUE` (nil) to clear.
    func setValue(_ line: String?) { send(line.map { "VALUE \($0)" } ?? "VALUE") }
    /// Runs screensaver `name` on the pad for `seconds`, then returns (any input ends it).
    func previewSaver(_ name: String, seconds: Int = 10) { send("SAVER \(name) \(seconds)") }
    func previewBootAnimation() { send("BOOTANIM") }
    /// Puts the pad's screen to sleep now (its screensaver); any key or knob input wakes it.
    func sleepPadScreen() { send("SLEEP") }
    /// Asks the pad for its profiles.json (reply: `FILE …`, handled as `onFile`).
    func requestFile() { send("GET") }
    /// Shows the pad's CIRCUITPY drive until it is unplugged or reset (the pad restarts).
    func showDrive() { send("DRIVE") }

    /// Sends `data` as the pad's new profiles.json: `PUT <size> <crc>`, `PUTD <base64>` lines,
    /// `PUTEND` (§3). Throws only if the port isn't open; the lines are written on `writeQueue`
    /// (waiting while the pad's buffer is full), so the main thread never blocks. A write that
    /// fails or stalls is reported through `onPut` like a refusal; otherwise the pad answers
    /// `PUT OK <size>` (then reloads) or `ERR PUT …`, see `onPut`.
    func putFile(_ data: Data) throws {
        guard let h = port else { throw SyncError("the pad isn't connected") }
        var lines = ["PUT \(data.count) \(String(format: "%08x", CRC32.checksum(data)))\n"]
        var i = 0
        while i < data.count {
            let end = min(i + 384, data.count)
            lines.append("PUTD " + data[i..<end].base64EncodedString() + "\n")
            i = end
        }
        lines.append("PUTEND\n")
        append(.tx, "PUT \(data.count) bytes (\((data.count + 383) / 384) chunks)")
        // One block: other lines queued meanwhile go after the transfer, never inside it.
        writeQueue.async { [weak self] in
            for line in lines {
                guard let r = Self.writeAll(h, Array(line.utf8)) else { continue }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.writeFailed(r, on: h, what: "PUT") } }
                return
            }
        }
    }

    enum WriteFailure: Equatable {
        case closed, stalled, failed(String)
        var message: String {
            switch self {
            case .closed: return "the pad disconnected"
            case .stalled: return "the pad stopped reading"
            case .failed(let e): return "write failed: \(e)"
            }
        }
    }

    /// Back on main after a queued write failed on `h`.
    private func writeFailed(_ f: WriteFailure, on h: PortHandle, what: String) {
        if what == "PUT" { onPut?(f.message) }
        guard port === h else { return }        // that port is already closed
        switch f {
        case .closed: break
        case .stalled: append(.error, "\(what): \(f.message)")
        case .failed: close(reason: f.message)
        }
    }

    /// Runs on `writeQueue`. Writes every byte, waiting (poll, in short slices so a close is
    /// noticed quickly) while the port would block; 5 s without progress fails. nil = written.
    nonisolated private static func writeAll(_ h: PortHandle, _ bytes: [UInt8]) -> WriteFailure? {
        var off = 0, waited = 0
        while off < bytes.count {
            // The fd stays open until this queue runs the close queued by the read source's
            // cancel handler, so it is still ours here; `closing` says the link gave it up.
            if h.closing { return .closed }
            let n = bytes.withUnsafeBytes { write(h.fd, $0.baseAddress! + off, $0.count - off) }
            if n > 0 { off += n; waited = 0; continue }
            if n < 0 && errno != EAGAIN && errno != EINTR {
                return h.closing ? .closed : .failed(String(cString: strerror(errno)))
            }
            if waited >= 5000 { return .stalled }
            var p = pollfd(fd: h.fd, events: Int16(POLLOUT), revents: 0)
            _ = poll(&p, 1, 100)
            waited += 100
        }
        return nil
    }

    // MARK: Receiving

    private func readAvailable() {
        guard let h = port else { return }
        let n = readBuf.withUnsafeMutableBytes { read(h.fd, $0.baseAddress, $0.count) }
        if n <= 0 {
            if n == 0 || (errno != EAGAIN && errno != EINTR) {
                close(reason: n == 0 ? "port closed" : String(cString: strerror(errno)))
            }
            return
        }
        rx.append(contentsOf: readBuf[0..<n])
        while let nl = rx.firstIndex(of: 0x0A) {
            let line = String(decoding: rx[rx.startIndex..<nl], as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            rx.removeSubrange(rx.startIndex...nl)
            if !line.isEmpty { handle(line) }
        }
        if rx.count > 64 * 1024 { rx.removeAll() }   // garbage guard
    }

    /// Parses one device→host line. Internal for tests.
    func handle(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        let cmd = String(parts[0])
        let rest = parts.count > 1 ? String(parts[1]) : ""
        switch cmd {
        case "CUTPAD":
            append(.rx, line)
            let f = rest.split(separator: " ").map(String.init)
            let pv = f.first, fw = f.count > 1 ? f[1] : nil, n = f.count > 2 ? Int(f[2]) : nil
            if protocolVersion != pv { protocolVersion = pv }
            if firmwareVersion != fw { firmwareVersion = fw }
            if deviceProfileCount != n { deviceProfileCount = n }
            let fs = f.dropFirst(3).contains("FS")
            if fileTransfer != fs { fileTransfer = fs }
            if !connected { connected = true }
            if pinnedId != nil { pinnedId = nil }
            if padAsleep { padAsleep = false }
            onHello?()
            // A pad that restarted on its own (reload after PUT/RELOAD) forgot the frontmost app:
            // tell it now rather than at the next heartbeat (up to 4 s on the default profile).
            if let app = frontmostBundleId { send("APP \(app)", quiet: true) }
            // A pad that (re)connects while the Mac's screen is off/locked goes to sleep too.
            if hostScreenAsleep { send("SLEEP") }
        case "PROFILE":
            append(.rx, line)
            let f = rest.split(separator: " ", maxSplits: 1).map(String.init)
            guard let id = f.first else { return }
            if !connected { connected = true }
            let name = f.count > 1 ? f[1] : id
            if currentProfileId != id { currentProfileId = id }
            if currentProfileName != name { currentProfileName = name }
            if !live.pressedKeys.isEmpty { live.pressedKeys = [] }
            onProfile?(id)
        case "RUN":
            append(.rx, line)
            do {
                let a = try JSONDecoder().decode(Action.self, from: Data(rest.utf8))
                onRun?(a, rest)
            } catch {
                append(.error, "Bad RUN payload: \(error.localizedDescription)")
            }
        case "EV":
            append(.rx, line)
            handleEvent(rest)
        case "SLEEP":
            append(.rx, line)
            let asleep = rest == "1"
            if padAsleep != asleep { padAsleep = asleep }
        case "FILED":
            guard let size = incoming?.size else { return }
            guard let d = Data(base64Encoded: rest) else {
                incoming = nil; append(.error, "Bad FILED line from the pad"); return
            }
            // More than announced (or than any real profiles.json): drop it rather than grow.
            guard incoming!.data.count + d.count <= min(size, Self.maxFileSize) else {
                incoming = nil; append(.error, "The pad's profiles.json is larger than announced; dropped"); return
            }
            incoming!.data.append(d)   // in place: no copy of the buffer per line
        case "FILE":
            handleFile(rest)
        case "PUT":
            append(.rx, line)
            if rest.hasPrefix("OK") { onPut?(nil) }
        case "ERR":
            append(.error, line)
            if lastError != rest { lastError = rest }
            if rest.hasPrefix("PUT ") { onPut?(String(rest.dropFirst(4))) }
        default:
            append(.rx, line)   // unknown lines ignored (but visible in the console)
        }
    }

    /// `FILE NONE` · `FILE <size> <crc>` (start) · `FILE END` (check and deliver).
    private func handleFile(_ rest: String) {
        let f = rest.split(separator: " ").map(String.init)
        switch f.first {
        case "NONE":
            append(.rx, "FILE NONE")
            incoming = nil
            onFile?(nil)
        case "END":
            guard let inc = incoming else { return }
            incoming = nil
            if inc.data.count == inc.size, CRC32.checksum(inc.data) == inc.crc {
                append(.rx, "FILE \(inc.size) bytes")
                onFile?(inc.data)
            } else {
                append(.error, "The pad's profiles.json arrived damaged (\(inc.data.count)/\(inc.size) bytes)")
            }
        default:
            if f.count >= 2, let size = Int(f[0]), let crc = UInt32(f[1], radix: 16) {
                guard (0...Self.maxFileSize).contains(size) else {
                    incoming = nil; append(.error, "The pad announced a \(size)-byte profiles.json; ignored"); return
                }
                var d = Data(); d.reserveCapacity(size)
                incoming = (size, crc, d)
            }
        }
    }

    private func handleEvent(_ s: String) {
        let f = s.split(separator: " ").map(String.init)
        guard f.count >= 2 else { return }
        console.noteEvent(s)
        if f[0] == "KEY", f.count >= 3, let n = Int(f[1]), (0..<6).contains(n) {
            let down = f[2] == "DOWN"
            if down { live.pressedKeys.insert(n) } else { live.pressedKeys.remove(n) }
            events.send(.key(n, down: down))
        } else if f[0] == "KNOB" {
            switch f[1] {
            case "DOWN": live.knobDown = true; events.send(.knobPress(down: true))
            case "UP": live.knobDown = false; events.send(.knobPress(down: false))
            default:
                if let raw = Int(f[1].hasPrefix("+") ? String(f[1].dropFirst()) : f[1]) {
                    // Real turns are a few steps; clamp so a garbled number can't overflow (trap).
                    let d = max(-10_000, min(10_000, raw))
                    let (sum, over) = live.knobPosition.addingReportingOverflow(d)
                    live.knobPosition = over ? (d > 0 ? Int.max : Int.min) : sum
                    events.send(.knobTurn(d))
                }
            }
        }
    }

    func append(_ kind: LogEntry.Kind, _ text: String) {
        console.append(kind, text)
        if Self.debugLog {
            try? FileHandle.standardError.write(contentsOf: Data("[\(kind)] \(text)\n".utf8))
        }
    }

    func clearLog() { console.clear() }
}

/// The open port's fd, shared by the main actor and the write queue. `closing` is set (main)
/// before the fd is closed (write queue), so a queued write gives up instead of using it.
final class PortHandle: @unchecked Sendable {
    let fd: Int32
    private let lock = NSLock()
    private var _closing = false
    init(fd: Int32) { self.fd = fd }
    var closing: Bool { lock.lock(); defer { lock.unlock() }; return _closing }
    func markClosing() { lock.lock(); _closing = true; lock.unlock() }
}

/// CRC-32 (IEEE, as zlib and CircuitPython's binascii.crc32).
enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 { c = c & 1 != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func checksum(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in data { c = table[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }
}
