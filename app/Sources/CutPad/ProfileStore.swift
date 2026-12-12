// Owns the Mac copy of profiles.json: load/seed, debounced autosave, validation.
import Foundation
import Combine

@MainActor
final class ProfileStore: ObservableObject {
    @Published var doc: ProfilesDoc {
        didSet {
            guard doc != oldValue else { return }
            issues = Validator.validate(doc)
            dirty = true
            scheduleSave()
        }
    }
    @Published private(set) var issues: [Issue] = []
    @Published private(set) var dirty = false
    @Published private(set) var lastSaved: Date?
    @Published var lastError: String?

    /// Fires after every successful save (used for auto-sync).
    let didSave = PassthroughSubject<Void, Never>()
    let fileURL: URL
    private var saveWork: DispatchWorkItem?
    static let saveDelay: TimeInterval = 0.6

    var errors: [Issue] { issues.filter { $0.severity == .error } }
    var hasErrors: Bool { issues.contains { $0.severity == .error } }

    nonisolated static var defaultFileURL: URL {
        if let p = ProcessInfo.processInfo.environment["CUTPAD_PROFILES"], !p.isEmpty {
            return URL(fileURLWithPath: (p as NSString).expandingTildeInPath)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CutPad/profiles.json")
    }

    init(fileURL: URL? = nil) {
        let fileURL = fileURL ?? ProfileStore.defaultFileURL
        self.fileURL = fileURL
        var loaded: ProfilesDoc?
        var err: String?
        if let data = try? Data(contentsOf: fileURL) {
            do { loaded = try ProfileCoding.decode(data) } catch {
                // Keep the unreadable file for the user, then start from defaults.
                let bad = fileURL.deletingPathExtension()
                    .appendingPathExtension("bad-\(Int(Date().timeIntervalSince1970)).json")
                try? FileManager.default.copyItem(at: fileURL, to: bad)
                err = "Couldn't read \(fileURL.lastPathComponent) (\(error.localizedDescription)). A copy was saved as \(bad.lastPathComponent); defaults were loaded."
            }
        }
        let seeded = loaded == nil
        self.doc = loaded ?? ProfileStore.bundledDefault()
        self.issues = Validator.validate(self.doc)
        self.lastError = err
        if seeded { saveNow() }
    }

    // MARK: Defaults

    /// Locates the bundled profiles.default.json: Contents/Resources of the .app, the SwiftPM
    /// resource bundle next to the executable (swift run / build dir), or the repo's spec/.
    static func bundledDefaultURL() -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []
        if let u = Bundle.main.url(forResource: "profiles.default", withExtension: "json") { candidates.append(u) }
        let bundleName = "CutPad_CutPad.bundle"
        var dirs: [URL] = []
        if let r = Bundle.main.resourceURL { dirs.append(r) }
        dirs.append(Bundle.main.bundleURL)
        if let exe = Bundle.main.executableURL { dirs.append(exe.deletingLastPathComponent()) }
        for d in dirs {
            candidates.append(d.appendingPathComponent(bundleName).appendingPathComponent("profiles.default.json"))
            candidates.append(d.appendingPathComponent(bundleName).appendingPathComponent("Contents/Resources/profiles.default.json"))
        }
        // Source tree fallback (development): <file>/../Resources and repo spec/.
        #if DEBUG   // no source paths in release builds
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        candidates.append(src.appendingPathComponent("Resources/profiles.default.json"))
        #endif
        return candidates.first { fm.fileExists(atPath: $0.path) }
    }

    static func bundledDefault() -> ProfilesDoc {
        if let u = bundledDefaultURL(), let d = try? Data(contentsOf: u), let doc = try? ProfileCoding.decode(d) {
            return doc
        }
        // Last resort: a minimal valid set.
        var desktop = Profile.blank(id: "desktop", name: "DESKTOP")
        desktop.keys[0] = Key(label: "PLAY", toast: "PLAY/PAUSE", tap: .media("PLAY_PAUSE"))
        var meet = Profile.blank(id: "meet", name: "MEET")
        meet.color = "#00FF40"
        meet.keys[0] = Key(label: "MIC", toast: "MIC", tap: .host("mic_toggle", arg: nil), bind: "mic")
        return ProfilesDoc(profiles: [desktop, meet])
    }

    func restoreDefaults() { doc = ProfileStore.bundledDefault() }

    /// The bundled default, decoded once (the editor asks for it per profile row).
    private static var cachedDefault: ProfilesDoc?
    static var bundledDefaultCached: ProfilesDoc {
        if let d = cachedDefault { return d }
        let d = bundledDefault()
        cachedDefault = d
        return d
    }

    /// The bundled default profile with the same id as this profile, if there is one.
    func defaultProfile(for uid: UUID) -> Profile? {
        guard let i = index(of: uid) else { return nil }
        return Self.bundledDefaultCached.profile(id: doc.profiles[i].id)
    }

    /// True if "Reset to Default" can apply (a bundled default with the same id exists).
    func hasDefault(_ uid: UUID) -> Bool { defaultProfile(for: uid) != nil }

    /// True if the profile differs from its bundled default (nil if it has none).
    func differsFromDefault(_ uid: UUID) -> Bool? {
        guard let i = index(of: uid), let d = defaultProfile(for: uid) else { return nil }
        return !doc.profiles[i].sameContent(as: d)
    }

    /// Replaces one profile's content with its bundled default (same id; the uid is kept so
    /// selections stay valid). Returns false if no bundled default has this profile's id.
    @discardableResult
    func resetToDefault(_ uid: UUID) -> Bool {
        guard let i = index(of: uid), var d = defaultProfile(for: uid) else { return false }
        d.uid = doc.profiles[i].uid
        if doc.profiles[i] != d { doc.profiles[i] = d }
        return true
    }

    // MARK: Saving

    private func scheduleSave() {
        saveWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.saveNow() } }
        saveWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.saveDelay, execute: w)
    }

    func saveNow() {
        saveWork?.cancel(); saveWork = nil
        do {
            let fm = FileManager.default
            let dir = fileURL.deletingLastPathComponent()
            try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try ProfileCoding.pretty(doc).write(to: fileURL, options: .atomic)
            // Profiles can hold shell commands and personal URLs: owner-only, like the control
            // socket. Backups and .bad copies are copies of this file and keep its mode.
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            dirty = false
            lastSaved = Date()
            if lastError?.hasPrefix("Save failed") == true { lastError = nil }
            didSave.send()
        } catch {
            lastError = "Save failed: \(error.localizedDescription)"
        }
    }

    // MARK: Lookup & editing helpers

    func profile(id: String) -> Profile? { doc.profile(id: id) }
    func index(of uid: UUID) -> Int? { doc.profiles.firstIndex { $0.uid == uid } }

    func uniqueId(base: String) -> String {
        var b = String(base.lowercased().map { $0.isLetter || $0.isNumber ? $0 : "-" }.prefix(20))
        if b.isEmpty { b = "profile" }
        let ids = Set(doc.profiles.map(\.id))
        if !ids.contains(b) { return b }
        var n = 2
        while ids.contains("\(b)-\(n)") { n += 1 }
        return "\(b)-\(n)"
    }

    @discardableResult
    func addProfile(after uid: UUID? = nil) -> Profile {
        let id = uniqueId(base: "profile")
        let p = Profile.blank(id: id, name: "NEW")
        insert(p, after: uid)
        return p
    }

    @discardableResult
    func duplicate(_ uid: UUID) -> Profile? {
        guard let i = index(of: uid) else { return nil }
        var p = doc.profiles[i]
        p.uid = UUID()
        p.id = uniqueId(base: p.id)
        p.name = String((p.name + "2").prefix(Limits.profileName))
        insert(p, after: uid)
        return p
    }

    private func insert(_ p: Profile, after uid: UUID?) {
        if let uid, let i = index(of: uid) { doc.profiles.insert(p, at: i + 1) } else { doc.profiles.append(p) }
    }

    func delete(_ uid: UUID) {
        guard doc.profiles.count > 1 else { return }
        doc.profiles.removeAll { $0.uid == uid }
    }

    func move(from: IndexSet, to: Int) { doc.profiles.move(fromOffsets: from, toOffset: to) }

    /// Renames a profile id and rewrites every reference to it.
    func rename(uid: UUID, to newId: String) {
        guard let i = index(of: uid) else { return }
        let old = doc.profiles[i].id
        guard old != newId else { return }
        var d = doc
        d.profiles[i].id = newId
        func fix(_ a: Action) -> Action {
            switch a {
            case .profile(let to) where to == old: return .profile(newId)
            case .multi(let s, let delay): return .multi(s.map(fix), delayMs: delay)
            default: return a
            }
        }
        for j in d.profiles.indices {
            var p = d.profiles[j]
            p.onEnter = p.onEnter.map(fix)
            p.knob.press = fix(p.knob.press)
            p.knob.doublePress = p.knob.doublePress.map(fix)
            p.knob.turn.left = fix(p.knob.turn.left)
            p.knob.turn.right = fix(p.knob.turn.right)
            p.knob.turn.fastLeft = p.knob.turn.fastLeft.map(fix)
            p.knob.turn.fastRight = p.knob.turn.fastRight.map(fix)
            for k in p.keys.indices {
                p.keys[k].tap = fix(p.keys[k].tap)
                p.keys[k].double = p.keys[k].double.map(fix)
                if var h = p.keys[k].hold { h.left = fix(h.left); h.right = fix(h.right); p.keys[k].hold = h }
            }
            d.profiles[j] = p
        }
        if d.settings.fallbackProfile == old { d.settings.fallbackProfile = newId }
        if d.settings.meetingDefault == old { d.settings.meetingDefault = newId }
        for (h, pid) in d.settings.meetingUrls where pid == old { d.settings.meetingUrls[h] = newId }
        doc = d
    }
}
