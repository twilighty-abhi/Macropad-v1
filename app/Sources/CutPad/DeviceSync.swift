// Sends profiles.json to the pad and tracks whether it matches the Mac copy. Two ways in:
// over the data serial port when the pad hides its CIRCUITPY drive (firmware 2.7+, `FS` in
// its hello; spec/SPEC.md §3), else by writing to the mounted CIRCUITPY drive.
// The pad gets `doc.padDoc`: only enabled profiles. Every comparison here uses that copy,
// so a pad without the Mac's disabled profiles is in sync.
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

    init(driveOverride: URL? = ProcessInfo.processInfo.environment["CUTPAD_DRIVE"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }) {
        self.driveOverride = driveOverride
    }

    static let fileName = "profiles.json"

    /// The mounted volume whose boot_out.txt mentions CircuitPython.
    static func findDrive() -> URL? {
        let fm = FileManager.default
        let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        let ordered = vols.sorted { a, b in (a.lastPathComponent == "CIRCUITPY") && b.lastPathComponent != "CIRCUITPY" }
        for v in ordered {
            let boot = v.appendingPathComponent("boot_out.txt")
            if let d = try? Data(contentsOf: boot), let s = String(data: d.prefix(4096), encoding: .utf8),
               s.contains("CircuitPython") {
                return v
            }
        }
        return nil
    }

    func locateDrive() -> URL? {
        if let o = driveOverride { return FileManager.default.fileExists(atPath: o.path) ? o : nil }
        return Self.findDrive()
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
    func refresh(doc: ProfilesDoc) {
        // Assign only on change: every @Published write invalidates the views observing this.
        let drive = locateDrive()
        setDrive(drive)
        let onDevice: Data
        if let drive {
            setReachable(true)
            guard let d = try? Data(contentsOf: drive.appendingPathComponent(Self.fileName)) else { setState(.missing); return }
            onDevice = d
        } else if viaSerial, let copy = serialCopy {
            setReachable(true)
            guard case .data(let d) = copy else { setState(.missing); return }
            onDevice = d
        } else {
            setReachable(false)
            setState(.noDrive)
            return
        }
        guard let local = try? ProfileCoding.compact(doc.padDoc) else { setState(.error("Encode failed")); return }
        setState(Self.same(onDevice, local) ? .inSync : .differs)
    }

    private func setDrive(_ u: URL?) { if driveURL != u { driveURL = u } }
    private func setReachable(_ r: Bool) { if reachable != r { reachable = r } }
    private func setState(_ s: State) { if state != s { state = s } }

    /// Same bytes, or the device copy decodes to the same content (e.g. written by another tool).
    /// `localCompact` is the compact pad copy (`padDoc`); disabled profiles in the device file
    /// are ignored, as the firmware ignores them.
    static func same(_ onDevice: Data, _ localCompact: Data) -> Bool {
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
        if locateDrive() == nil, viaSerial, let link { return try syncSerial(doc: doc, link: link) }
        guard let drive = locateDrive() else { throw SyncError("The pad isn't connected") }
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
        // Optimistic: the pad now holds `data`. An `ERR PUT` (putFinished) or the copy it sends
        // after reloading (GET on hello) corrects this.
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
