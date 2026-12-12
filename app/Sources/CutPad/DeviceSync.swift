// Sends profiles.json to the pad and tracks whether it matches the Mac copy. Two ways in:
// over the data serial port when the pad hides its CIRCUITPY drive (firmware 2.7+, `FS` in
// its hello; spec/SPEC.md §3), else by writing to the mounted CIRCUITPY drive.
// The pad gets `doc.padDoc`: only enabled profiles. Every comparison here uses that copy,
// so a pad without the Mac's disabled profiles is in sync.
import AppKit
import Foundation

@MainActor
final class DeviceSync: ObservableObject {
    enum State: Equatable {
        case noDrive
        case inSync
        case differs
        case missing       // drive present, no profiles.json on it
        case error(String)

        var title: String {
            switch self {
            case .noDrive: return "Pad not connected"
            case .inSync: return "In sync"
            case .differs: return "Device copy differs"
            case .missing: return "Not on device yet"
            case .error(let e): return e
            }
        }
        var needsSync: Bool { self == .differs || self == .missing }
    }

    @Published private(set) var driveURL: URL?
    @Published private(set) var state: State = .noDrive
    @Published private(set) var lastSync: Date?
    @Published private(set) var syncing = false
    /// The pad can be read and written now: drive mounted, or serial transfer with its copy known.
    @Published private(set) var reachable = false

    /// The pad's profiles.json as last received over serial (`GET`). nil = not known yet.
    private var serialCopy: SerialCopy?
    enum SerialCopy: Equatable { case none, data(Data) }
    private var putTimeout: DispatchWorkItem?
    /// The serial link, for pads that hide their drive. Set by AppModel.
    weak var link: DeviceLink?

    let driveOverride: URL?

    /// The CIRCUITPY drive found by the last scan: `.none` = not scanned since the last
    /// mount/unmount/rename, `.some(nil)` = no drive. Scans run on `ioQueue`, never on main.
    private var driveCache: URL??
    private var scanGeneration = 0
    private var scanning = false
    /// Bumped by every refresh, so a slower background refresh never overwrites a newer result.
    private var refreshGeneration = 0
    /// The doc of the last refresh, to re-check when a scan finds (or loses) the drive.
    private var lastDoc: ProfilesDoc?
    private let ioQueue = DispatchQueue(label: "cutpad.drive", qos: .utility)
    private let volumeObservers = ObserverBag(NSWorkspace.shared.notificationCenter)

    init(driveOverride: URL? = ProcessInfo.processInfo.environment["CUTPAD_DRIVE"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }) {
        self.driveOverride = driveOverride
        if driveOverride == nil { watchVolumes() }
    }

    nonisolated static let fileName = "profiles.json"

    private func watchVolumes() {
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification] {
            volumeObservers.add(name) { [weak self] note in
                let vol = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL
                MainActor.assumeIsolated { self?.volumesChanged(name, vol) }
            }
        }
    }

    private func volumesChanged(_ name: Notification.Name, _ vol: URL?) {
        if name == NSWorkspace.didUnmountNotification, case let cached?? = driveCache, let vol {
            // Another volume went away: the cached drive still stands. Ours: known gone, no scan.
            guard vol.standardizedFileURL == cached.standardizedFileURL else { return }
            driveCache = .some(nil)
            scanGeneration += 1
            recheck()
            return
        }
        driveCache = nil
        scanGeneration += 1
        scanDrive()
    }

    /// Finds the drive on `ioQueue` and publishes it on main (then re-checks the copy on it).
    private func scanDrive() {
        guard !scanning else { return }
        scanning = true
        let gen = scanGeneration
        ioQueue.async { [weak self] in
            let found = Self.findDrive()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scanning = false
                    // A mount/unmount arrived meanwhile: scan again for the newer state.
                    guard gen == self.scanGeneration else { self.scanDrive(); return }
                    self.driveCache = .some(found)
                    self.recheck()
                }
            }
        }
    }

    private func recheck() {
        if let doc = lastDoc { refreshInBackground(doc: doc) } else { setDrive(locateDrive()) }
    }

    /// The local, removable volume whose boot_out.txt mentions CircuitPython. Volume names and
    /// flags come from resource keys, so only candidate drives are read (never network or
    /// internal disks). Does file I/O: call it off the main thread.
    nonisolated static func findDrive() -> URL? {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.volumeIsLocalKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeNameKey]
        let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var candidates: [(url: URL, named: Bool)] = []
        for v in vols {
            guard let r = try? v.resourceValues(forKeys: Set(keys)), r.volumeIsLocal == true,
                  r.volumeIsRemovable == true || r.volumeIsEjectable == true else { continue }
            candidates.append((v, (r.volumeName ?? v.lastPathComponent) == "CIRCUITPY"))
        }
        // CIRCUITPY first (the usual name); a renamed drive is still found by its boot_out.txt.
        for c in candidates.sorted(by: { $0.named && !$1.named }) {
            let boot = c.url.appendingPathComponent("boot_out.txt")
            if let d = try? Data(contentsOf: boot), let s = String(data: d.prefix(4096), encoding: .utf8),
               s.contains("CircuitPython") {
                return c.url
            }
        }
        return nil
    }

    /// The drive, from the cache (no volume scan on main). Not scanned yet: starts a background
    /// scan and answers nil until it publishes.
    func locateDrive() -> URL? {
        if let o = driveOverride { return FileManager.default.fileExists(atPath: o.path) ? o : nil }
        if let cached = driveCache { return cached }
        scanDrive()
        return driveURL
    }

    /// Profiles go over the serial port: the pad said `FS` (its drive is hidden) and no drive is mounted.
    var viaSerial: Bool { driveURL == nil && (link?.connected ?? false) && (link?.fileTransfer ?? false) }

    /// Where the pad's copy lives, for the UI.
    var locationText: String {
        if let d = driveURL { return d.path }
        if viaSerial { return "USB serial (drive hidden)" }
        return "Not connected"
    }

    /// The pad's copy as received over serial (nil: none on the pad). Also ends a running PUT wait.
    func received(_ data: Data?, doc: ProfilesDoc) {
        serialCopy = data.map { .data($0) } ?? SerialCopy.none
        refresh(doc: doc)
    }

    /// The serial link dropped or the pad restarted: its copy must be fetched again.
    func forgetSerialCopy(doc: ProfilesDoc) {
        serialCopy = nil
        refresh(doc: doc)
    }

    /// Re-checks the drive and compares the device copy with `doc` (its enabled profiles).
    /// Synchronous (callers read `state` right after); the drive comes from the cache, so this
    /// reads at most profiles.json. Periodic checks should use `refreshInBackground`.
    func refresh(doc: ProfilesDoc) {
        lastDoc = doc
        refreshGeneration += 1
        let drive = locateDrive()
        apply(drive: drive, Self.evaluate(drive: drive, serial: viaSerial ? serialCopy : nil, doc: doc))
    }

    /// Like `refresh`, but reads the drive's copy, encodes and compares on a background queue,
    /// publishing on main (for the menu-open / 3 s editor checks and mount events).
    func refreshInBackground(doc: ProfilesDoc) {
        lastDoc = doc
        refreshGeneration += 1
        let gen = refreshGeneration
        let drive = locateDrive(), serial = viaSerial ? serialCopy : nil
        let snapshot = DocSnapshot(doc: doc)   // a value copy, safe to hand to the queue
        ioQueue.async { [weak self] in
            let r = Self.evaluate(drive: drive, serial: serial, doc: snapshot.doc)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, gen == self.refreshGeneration else { return }   // a newer refresh won
                    self.apply(drive: drive, r)
                }
            }
        }
    }

    /// Reachable + state for a drive (its profiles.json) or the serial copy. No main-actor state.
    nonisolated private static func evaluate(drive: URL?, serial: SerialCopy?, doc: ProfilesDoc) -> (reachable: Bool, state: State) {
        let onDevice: Data
        if let drive {
            guard let d = try? Data(contentsOf: drive.appendingPathComponent(fileName)) else { return (true, .missing) }
            onDevice = d
        } else if let serial {
            guard case .data(let d) = serial else { return (true, .missing) }
            onDevice = d
        } else {
            return (false, .noDrive)
        }
        guard let local = try? ProfileCoding.compact(doc.padDoc) else { return (true, .error("Encode failed")) }
        return (true, same(onDevice, local) ? .inSync : .differs)
    }

    private func apply(drive: URL?, _ r: (reachable: Bool, state: State)) {
        // Assign only on change: every @Published write invalidates the views observing this.
        setDrive(drive)
        setReachable(r.reachable)
        setState(r.state)
    }

    private func setDrive(_ u: URL?) { if driveURL != u { driveURL = u } }
    private func setReachable(_ r: Bool) { if reachable != r { reachable = r } }
    private func setState(_ s: State) { if state != s { state = s } }

    /// Same bytes, or the device copy decodes to the same content (e.g. written by another tool).
    /// `localCompact` is the compact pad copy (`padDoc`); disabled profiles in the device file
    /// are ignored, as the firmware ignores them.
    nonisolated static func same(_ onDevice: Data, _ localCompact: Data) -> Bool {
        if onDevice == localCompact { return true }
        guard let d = try? ProfileCoding.decode(onDevice), let c = try? ProfileCoding.compact(d.padDoc) else { return false }
        return c == localCompact
    }

    /// The device's profiles.json: nil if no drive / no file, else decoded or the decode error.
    func readDeviceDoc() -> Result<ProfilesDoc, Error>? {
        let data: Data
        if let drive = locateDrive() {
            guard let d = try? Data(contentsOf: drive.appendingPathComponent(Self.fileName)) else { return nil }
            data = d
        } else if viaSerial, case .data(let d)? = serialCopy {
            data = d
        } else {
            return nil
        }
        return Result { try ProfileCoding.decode(data) }
    }

    /// Sends the compact pad copy (enabled profiles only). On a drive: profiles.json.tmp + rename.
    /// Over serial: `PUT` (the pad checks it, renames and reloads; `putFinished` reports back).
    /// Returns where it went. Throws on failure.
    @discardableResult
    func sync(doc: ProfilesDoc) throws -> String {
        let drive = locateDrive()
        if drive == nil, viaSerial, let link { return try syncSerial(doc: doc, link: link) }
        guard let drive else { throw SyncError("The pad isn't connected") }
        syncing = true
        defer { syncing = false }
        let data = try ProfileCoding.compact(doc.padDoc)
        let file = drive.appendingPathComponent(Self.fileName)
        let tmp = drive.appendingPathComponent(Self.fileName + ".tmp")
        // Skip the write (and the device reload it causes) if nothing changed.
        if let existing = try? Data(contentsOf: file), Self.same(existing, data) {
            lastSync = Date(); refresh(doc: doc); return file.path
        }
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let h = try FileHandle(forWritingTo: tmp)
        do {
            try h.truncate(atOffset: 0)
            try h.write(contentsOf: data)
            try h.synchronize()
            try h.close()
        } catch {
            try? h.close()
            throw error
        }
        if rename(tmp.path, file.path) != 0 {
            throw SyncError("rename failed: \(String(cString: strerror(errno)))")
        }
        lastSync = Date()
        refresh(doc: doc)
        return file.path
    }

    private func syncSerial(doc: ProfilesDoc, link: DeviceLink) throws -> String {
        let data = try ProfileCoding.compact(doc.padDoc)
        if case .data(let d)? = serialCopy, Self.same(d, data) {
            lastSync = Date(); refresh(doc: doc); return "the pad (unchanged)"
        }
        syncing = true
        do { try link.putFile(data) } catch { syncing = false; throw error }
        // Optimistic: the pad now holds `data`. An `ERR PUT` or a failed write (both reach
        // putFinished via the link's onPut) or the copy it sends after reloading (GET on hello)
        // corrects this.
        serialCopy = .data(data)
        lastSync = Date()
        refresh(doc: doc)
        putTimeout?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.putFinished(nil) } }
        putTimeout = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: w)
        return "the pad over USB serial"
    }

    /// The pad answered a PUT (or 10 s passed): nil = written, else its error.
    func putFinished(_ error: String?) {
        putTimeout?.cancel(); putTimeout = nil
        if syncing { syncing = false }
        guard let error else { return }
        serialCopy = nil
        setState(.error("Pad: \(error)"))
        link?.requestFile()          // learn what it actually holds
    }
}

struct SyncError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}

/// NotificationCenter observers removed when the owner goes away (deinit needs no actor).
final class ObserverBag {
    private let center: NotificationCenter
    private var tokens: [NSObjectProtocol] = []
    init(_ center: NotificationCenter) { self.center = center }
    func add(_ name: Notification.Name, _ f: @escaping @Sendable (Notification) -> Void) {
        tokens.append(center.addObserver(forName: name, object: nil, queue: .main, using: f))
    }
    deinit { tokens.forEach(center.removeObserver) }
}

/// ProfilesDoc is a plain value type (not marked Sendable); a copy is safe on another queue.
private struct DocSnapshot: @unchecked Sendable { let doc: ProfilesDoc }
