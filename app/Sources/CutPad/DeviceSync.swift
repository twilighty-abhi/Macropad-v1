// Writes profiles.json to the CIRCUITPY drive and tracks whether it matches the Mac copy.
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
            case .noDrive: return "Drive not mounted"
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

    /// Re-checks the drive and compares the device copy with `doc` (its enabled profiles).
    func refresh(doc: ProfilesDoc) {
        // Assign only on change: every @Published write invalidates the views observing this.
        guard let drive = locateDrive() else { setDrive(nil); setState(.noDrive); return }
        setDrive(drive)
        let file = drive.appendingPathComponent(Self.fileName)
        guard let onDevice = try? Data(contentsOf: file) else { setState(.missing); return }
        guard let local = try? ProfileCoding.compact(doc.padDoc) else { setState(.error("Encode failed")); return }
        setState(Self.same(onDevice, local) ? .inSync : .differs)
    }

    private func setDrive(_ u: URL?) { if driveURL != u { driveURL = u } }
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
        guard let drive = locateDrive(),
              let data = try? Data(contentsOf: drive.appendingPathComponent(Self.fileName)) else { return nil }
        return Result { try ProfileCoding.decode(data) }
    }

    /// Writes the compact pad copy (enabled profiles only) via profiles.json.tmp + rename. Throws on failure.
    @discardableResult
    func sync(doc: ProfilesDoc) throws -> URL {
        guard let drive = locateDrive() else { throw SyncError("CIRCUITPY drive not found") }
        syncing = true
        defer { syncing = false }
        let data = try ProfileCoding.compact(doc.padDoc)
        let file = drive.appendingPathComponent(Self.fileName)
        let tmp = drive.appendingPathComponent(Self.fileName + ".tmp")
        // Skip the write (and the device reload it causes) if nothing changed.
        if let existing = try? Data(contentsOf: file), Self.same(existing, data) {
            lastSync = Date(); refresh(doc: doc); return file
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
        return file
    }
}

struct SyncError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
