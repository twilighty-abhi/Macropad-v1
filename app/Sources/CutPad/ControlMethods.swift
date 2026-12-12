// Control API methods (spec/SPEC.md §9), run on the main actor by ControlServer.
//
// Every edit is computed on a copy of the document, validated, then assigned to
// `store.doc` in one step, exactly like a UI edit (editor updates live, autosave, auto-sync).
// An edit that would ADD validation errors is refused with code 2 (details = the new
// problems); errors that were already there don't block unrelated edits.
//
// Undo: the editor's UndoManager belongs to its window (it only exists while the window is
// open, and API edits aren't registered on it), so the API keeps its own stack of the last
// 20 API edits (before/after snapshots). `undo` restores the previous document when the
// current one is still exactly what the last API edit produced; otherwise the last change was
// made in the editor, so it asks the editor window's UndoManager (if the window is open).
//
// Problem objects (validation details, `validate`, `warnings`):
//   {"message": "…", "severity": "error"|"warning", "profile": "<id>"|null, "slot": 1…6|"knob"|null}
import AppKit
import CutPadSystem
import Foundation

struct ControlError: Error {
    let code: Int
    let message: String
    var details: Any? = nil

    static let unknownMethod = -32601
    static let badParams = -32602
    static let notFound = 1
    static let validation = 2
    static let padNotConnected = 3
    static let busy = 4

    static func bad(_ m: String) -> ControlError { ControlError(code: badParams, message: m) }
    static func notFound(_ m: String) -> ControlError { ControlError(code: notFound, message: m) }
}

@MainActor
final class ControlMethods {
    let model: AppModel
    var store: ProfileStore { model.store }

    private struct UndoStep { let method: String; let before: ProfilesDoc; let after: ProfilesDoc }
    private var undoStack: [UndoStep] = []
    static let undoLimit = 20

    init(model: AppModel) { self.model = model }

    /// Runs one request and returns the encoded reply line.
    func handle(_ r: ControlRequest) async -> Data {
        do {
            let result = try await call(r.method, Params(raw: r.params))
            return ControlServer.encode(["id": r.id ?? NSNull(), "result": result])
        } catch let e as ControlError {
            return ControlServer.encodeError(id: r.id, code: e.code, message: e.message, details: e.details)
        } catch {
            return ControlServer.encodeError(id: r.id, code: -32603, message: "internal error: \(error.localizedDescription)", details: nil)
        }
    }

    static let methodNames = ["status", "profiles.list", "profiles.get", "profiles.put", "profiles.create",
                              "profiles.delete", "profiles.move", "profiles.rename", "slots.get", "slots.set",
                              "slots.clear", "slots.swap", "presets.list", "apps.list", "validate", "sync",
                              "pad.show", "pad.drive", "settings.get", "settings.set", "export", "import", "undo"]

    func call(_ method: String, _ p: Params) async throws -> Any {
        switch method {
        case "status": return status()
        case "profiles.list": return profilesList()
        case "profiles.get": return try profilesGet(p)
        case "profiles.put": return try profilesPut(p)
        case "profiles.create": return try profilesCreate(p)
        case "profiles.delete": return try profilesDelete(p)
        case "profiles.move": return try profilesMove(p)
        case "profiles.rename": return try profilesRename(p)
        case "slots.get": return try slotsGet(p)
        case "slots.set": return try slotsSet(p)
        case "slots.clear": return try slotsClear(p)
        case "slots.swap": return try slotsSwap(p)
        case "presets.list": return try presetsList(p)
        case "apps.list": return try await appsList(p)
        case "validate": return try validate(p)
        case "sync": return try await syncNow(p)
        case "pad.show": return try padShow(p)
        case "pad.drive": return try padDrive()
        case "settings.get": return Self.json(store.doc.settings)
        case "settings.set": return try settingsSet(p)
        case "export": return try export(p)
        case "import": return try importDoc(p)
        case "undo": return undo()
        default:
            throw ControlError(code: ControlError.unknownMethod, message: "unknown method “\(method)”",
                               details: Self.methodNames)
        }
    }

    // MARK: - Status

    func status() -> [String: Any] {
        let link = model.link
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
        var padProfile: Any = NSNull()
        if let id = link.currentProfileId {
            padProfile = ["id": id, "name": link.currentProfileName ?? store.profile(id: id)?.name ?? id]
        }
        var call: Any = NSNull()
        if let c = model.bridge.activeCall {
            call = ["site": c.siteHost ?? c.site, "mic": c.mic, "cam": c.cam]
        }
        let (state, detail) = Self.syncState(model.syncStatus)
        return [
            "app": ["version": version],
            "pad": ["connected": link.connected, "firmware": orNull(link.firmwareVersion),
                    "port": orNull(link.portPath), "profile": padProfile, "pinned": orNull(link.pinnedId)],
            "sync": ["state": state, "detail": detail],
            "bridge": ["clients": model.bridge.browsers, "call": call],
            "meeting": ["active": model.meeting.inMeeting, "profile": orNull(model.meeting.meetingProfileId)],
        ]
    }

    static func syncState(_ s: SyncStatus) -> (String, String) {
        let state: String
        switch s {
        case .synced: state = "synced"
        case .syncing: state = "syncing"
        case .waitingForPad: state = "waiting_for_pad"
        case .noPad: state = "no_pad"
        case .blocked: state = "blocked"
        case .conflict: state = "conflict"
        case .notSynced: state = "not_synced"
        case .failed: state = "failed"
        @unknown default: state = "unknown"
        }
        return (state, s.title)
    }

    // MARK: - Profiles

    func profilesList() -> [[String: Any]] {
        // onPad: the pad's drive copy has this profile with the same content; without the drive,
        // whether every local edit has been synced. A disabled profile is never on the pad.
        // enabled / picker are always given (the profile JSON omits them when default).
        var device: ProfilesDoc?
        if case .success(let d)? = model.sync.readDeviceDoc() { device = d.padDoc }
        let allSynced = !model.pendingSync
        return store.doc.profiles.map { p in
            let onPad: Bool
            if !p.enabled { onPad = false }
            else if let device { onPad = device.profile(id: p.id).map { $0.sameContent(as: p) } ?? false }
            else { onPad = allSynced }
            return ["id": p.id, "name": p.name, "apps": p.apps, "color": p.color, "onPad": onPad,
                    "enabled": p.enabled, "picker": p.picker, "pickerEffective": p.effectivePicker]
        }
    }

    func profilesGet(_ p: Params) throws -> Any {
        let id = try p.string("id")
        let prof = store.doc.profiles[try index(of: id)]
        // The file omits enabled / picker when default; the reply always has them.
        guard var o = Self.json(prof) as? [String: Any] else { return NSNull() }
        o["enabled"] = prof.enabled
        o["picker"] = prof.picker
        return o
    }

    func profilesPut(_ p: Params) throws -> Any {
        let raw = try p.object("profile")
        var prof: Profile = try Params.decode(Profile.self, raw, "profile")
        var d = store.doc
        if let i = d.profiles.firstIndex(where: { $0.id == prof.id }) {
            prof.uid = d.profiles[i].uid
            // Profile JSON omits enabled / picker when default; a replacement that doesn't
            // mention them keeps the current ones (an old export doesn't turn a profile back on).
            if raw["enabled"] == nil { prof.enabled = d.profiles[i].enabled }
            if raw["picker"] == nil { prof.picker = d.profiles[i].picker }
            d.profiles[i] = prof
        } else {
            prof.uid = UUID()
            d.profiles.append(prof)
        }
        try commit("profiles.put", d)
        return ["id": prof.id, "warnings": problems(of: prof.id, severity: .warning)]
    }

    func profilesCreate(_ p: Params) throws -> Any {
        let name = try p.string("name")
        let apps = try p.stringArray("apps")
        let template = try p.optString("template")
        let copyFrom = try p.optString("copyFrom")
        let wantID = try p.optString("id")
        if template != nil && copyFrom != nil { throw ControlError.bad("give template or copyFrom, not both") }

        var d = store.doc
        var prof: Profile
        if let copyFrom {
            prof = d.profiles[try index(of: copyFrom)]
        } else if let template {
            let cat = PresetCatalog.shared
            guard let t = cat.template(id: template) ?? cat.template(id: "template." + template) else {
                throw ControlError(code: ControlError.notFound, message: "no template “\(template)”",
                                   details: cat.templates.map(\.id))
            }
            prof = Profile.blank(id: "new", name: name)
            prof.knob = t.knob
            prof.keys = t.keys
        } else {
            prof = Profile.blank(id: "new", name: name)
        }
        prof.uid = UUID()
        prof.name = name
        if let apps { prof.apps = apps }
        let taken = Set(d.profiles.map(\.id))
        if let wantID {
            if taken.contains(wantID) { throw Self.validationError("id “\(wantID)” is already used") }
            prof.id = wantID
        } else {
            prof.id = ProfileStore.uniqueId(base: name, taken: taken)
        }
        d.profiles.append(prof)
        try commit("profiles.create", d)
        return ["id": prof.id, "name": prof.name]
    }

    func profilesDelete(_ p: Params) throws -> Any {
        let id = try p.string("id")
        let i = try index(of: id)
        guard store.doc.profiles.count > 1 else { throw Self.validationError("can't delete the last profile") }
        var d = store.doc
        d.profiles.remove(at: i)
        try commit("profiles.delete", d)
        return ["deleted": true]
    }

    func profilesMove(_ p: Params) throws -> Any {
        let id = try p.string("id")
        let to = try p.int("index")
        let i = try index(of: id)
        var d = store.doc
        guard (0..<d.profiles.count).contains(to) else {
            throw ControlError.bad("index must be 0…\(d.profiles.count - 1)")
        }
        let prof = d.profiles.remove(at: i)
        d.profiles.insert(prof, at: to)
        try commit("profiles.move", d)
        return ["order": store.doc.profiles.map(\.id)]
    }

    func profilesRename(_ p: Params) throws -> Any {
        let id = try p.string("id")
        let name = try p.optString("name")
        let newId = try p.optString("newId")
        if name == nil && newId == nil { throw ControlError.bad("give name and/or newId") }
        let i = try index(of: id)
        var d = store.doc
        if let name { d.profiles[i].name = name }
        if let newId, newId != id {
            guard Validator.isValidId(newId) else {
                throw Self.validationError("id “\(newId)” must be 1–24 chars of a–z, 0–9, -")
            }
            if d.profile(id: newId) != nil { throw Self.validationError("id “\(newId)” is already used") }
            d = Self.renamingProfile(d, from: id, to: newId)
        }
        try commit("profiles.rename", d)
        return ["id": newId ?? id, "name": d.profiles[i].name]
    }

    /// Renames a profile id and rewrites every reference to it (actions, settings).
    static func renamingProfile(_ doc: ProfilesDoc, from old: String, to new: String) -> ProfilesDoc {
        var d = doc
        func fix(_ a: Action) -> Action {
            switch a {
            case .profile(let to) where to == old: return .profile(new)
            case .multi(let s, let delay): return .multi(s.map(fix), delayMs: delay)
            default: return a
            }
        }
        for j in d.profiles.indices {
            var p = d.profiles[j]
            if p.id == old { p.id = new }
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
        if d.settings.fallbackProfile == old { d.settings.fallbackProfile = new }
        if d.settings.meetingDefault == old { d.settings.meetingDefault = new }
        for (h, pid) in d.settings.meetingUrls where pid == old { d.settings.meetingUrls[h] = new }
        return d
    }

    // MARK: - Slots

    func slotsGet(_ p: Params) throws -> Any {
        let i = try index(of: try p.string("profile"))
        let slot = try p.slot("slot")
        let prof = store.doc.profiles[i]
        switch slot {
        case .key(let k): return Self.slotJSON(k < prof.keys.count ? prof.keys[k] : Key())
        case .knob: return Self.slotJSON(prof.knob)
        }
    }

    /// Slot JSON for slots.get / slots.set replies: like the file, plus the double-click fields
    /// spelled out even when unset (the file omits them), so clients always see them.
    static func slotJSON(_ k: Key) -> Any {
        guard var o = json(k) as? [String: Any] else { return json(k) }
        if o["double"] == nil { o["double"] = NSNull() }
        if o["doubleToast"] == nil { o["doubleToast"] = "" }
        return o
    }
    static func slotJSON(_ k: Knob) -> Any {
        guard var o = json(k) as? [String: Any] else { return json(k) }
        if o["doublePress"] == nil { o["doublePress"] = NSNull() }
        return o
    }

    func slotsSet(_ p: Params) throws -> Any {
        let i = try index(of: try p.string("profile"))
        let slot = try p.slot("slot")
        let presetID = try p.optString("preset")
        let keyRaw = try p.optObject("key")
        let knobRaw = try p.optObject("knob")
        let label = try p.optString("label")
        let toast = try p.optString("toast")
        if [presetID != nil, keyRaw != nil, knobRaw != nil].filter({ $0 }).count > 1 {
            throw ControlError.bad("give only one of preset, key, knob")
        }
        var d = store.doc
        let cat = PresetCatalog.shared
        switch slot {
        case .key(let k):
            if knobRaw != nil { throw ControlError.bad("slot \(k + 1) is a key: use key, not knob") }
            if toast == nil, label == nil, presetID == nil, keyRaw == nil {
                throw ControlError.bad("give preset, key, label or toast")
            }
            d.profiles[i].padKeys()
            let old = d.profiles[i].keys[k]
            var key = old
            var textGiven = (label: false, toast: false)
            if let presetID {
                guard let pr = cat.keyPreset(id: presetID) else {
                    if cat.knobPreset(id: presetID) != nil { throw ControlError.bad("“\(presetID)” is a knob preset; slot \(k + 1) is a key") }
                    throw ControlError.notFound("no key preset “\(presetID)” (see presets.list)")
                }
                key = pr.key
                textGiven = (true, true)
            }
            if let keyRaw {
                key = try Params.decode(Key.self, keyRaw, "key")
                textGiven = (keyRaw["label"] != nil, keyRaw["toast"] != nil)
            }
            if let label { key.label = label }
            if let toast { key.toast = toast }
            // New action and no words for it: suggest them like the editor does.
            if key.tap != old.tap {
                if label == nil, !textGiven.label || key.label.isEmpty { key.label = LabelSuggest.label(for: key.tap) }
                if toast == nil, !textGiven.toast || key.toast.isEmpty { key.toast = LabelSuggest.toast(for: key.tap) }
            }
            d.profiles[i].keys[k] = key
            try commit("slots.set", d)
            return Self.slotJSON(store.doc.profiles[i].keys[k])
        case .knob:
            if keyRaw != nil { throw ControlError.bad("slot knob is the knob: use knob, not key") }
            if toast != nil { throw ControlError.bad("the knob has no toast") }
            if label == nil, presetID == nil, knobRaw == nil { throw ControlError.bad("give preset, knob or label") }
            var knob = d.profiles[i].knob
            if let presetID {
                guard let pr = cat.knobPreset(id: presetID) else {
                    if cat.keyPreset(id: presetID) != nil { throw ControlError.bad("“\(presetID)” is a key preset; the slot is the knob") }
                    throw ControlError.notFound("no knob preset “\(presetID)” (see presets.list kind=knob)")
                }
                knob = pr.knob
            }
            if let knobRaw { knob = try Params.decode(Knob.self, knobRaw, "knob") }
            if let label { knob.label = label }
            d.profiles[i].knob = knob
            try commit("slots.set", d)
            return Self.slotJSON(store.doc.profiles[i].knob)
        }
    }

    func slotsClear(_ p: Params) throws -> Any {
        let i = try index(of: try p.string("profile"))
        var d = store.doc
        switch try p.slot("slot") {
        case .key(let k): d.profiles[i].padKeys(); d.profiles[i].keys[k] = Key()
        case .knob: d.profiles[i].knob = Knob(label: "", turn: Turn(), press: .none)
        }
        try commit("slots.clear", d)
        return ["cleared": true]
    }

    func slotsSwap(_ p: Params) throws -> Any {
        let i = try index(of: try p.string("profile"))
        guard case .key(let a) = try p.slot("a"), case .key(let b) = try p.slot("b") else {
            throw ControlError.bad("slots.swap takes key slots 1–6 only")
        }
        var d = store.doc
        d.profiles[i].padKeys()
        d.profiles[i].keys.swapAt(a, b)
        try commit("slots.swap", d)
        return ["swapped": true]
    }

    // MARK: - Library

    func presetsList(_ p: Params) throws -> Any {
        let kind = try p.optString("kind")
        if let kind, !["key", "knob", "template"].contains(kind) { throw ControlError.bad("kind must be key, knob or template") }
        let category = try p.optString("category")?.lowercased()
        let query = (try p.optString("query"))?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let limit = try p.optInt("limit")
        if let limit, limit < 0 { throw ControlError.bad("limit must be ≥ 0") }

        let cat = PresetCatalog.shared
        if LibraryProfiles.update(store.doc.profiles) { cat.reload() }   // "profile:<id>" presets
        func matches(_ fields: [String]) -> Bool { query.isEmpty || fields.contains { $0.lowercased().contains(query) } }
        var out: [[String: Any]] = []
        if kind == nil || kind == "key" {
            for k in cat.keyPresets where (category == nil || k.category.lowercased() == category)
                && matches([k.id, k.title, k.subtitle, k.category] + k.keywords) {
                out.append(["id": k.id, "kind": "key", "title": k.title, "category": k.category,
                            "subtitle": k.subtitle, "label": k.key.label])
            }
        }
        if kind == nil || kind == "knob" {
            for k in cat.knobPresets where (category == nil || category == "knob") && matches([k.id, k.title, k.subtitle]) {
                out.append(["id": k.id, "kind": "knob", "title": k.title, "category": "Knob",
                            "subtitle": k.subtitle, "label": k.knob.label])
            }
        }
        if kind == nil || kind == "template" {
            for t in cat.templates where (category == nil || category == "template") && matches([t.id, t.title, t.summary]) {
                out.append(["id": t.id, "kind": "template", "title": t.title, "category": "Template",
                            "subtitle": t.summary, "label": ""])
            }
        }
        if let limit, out.count > limit { out = Array(out.prefix(limit)) }
        return out
    }

    func appsList(_ p: Params) async throws -> Any {
        let query = (try p.optString("query"))?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
        let limit = try p.optInt("limit")
        if let limit, limit < 0 { throw ControlError.bad("limit must be ≥ 0") }
        let apps: [LibraryApp]
        if let c = LibraryApps.cached { apps = c } else {
            // First use: scan off the main thread (LibraryApps caches it for the session).
            apps = await withCheckedContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async { cont.resume(returning: LibraryApps.scanNow()) }
            }
        }
        var out: [[String: Any]] = []
        for a in apps where query.isEmpty || a.name.lowercased().contains(query) || a.bundleID.lowercased().contains(query) {
            out.append(["bundleID": a.bundleID, "name": a.name, "path": a.path])
            if let limit, out.count >= limit { break }
        }
        return out
    }

    // MARK: - Validate / sync / pad

    func validate(_ p: Params) throws -> Any {
        var doc = store.doc
        if p.has("doc") { doc = try Self.decodeDoc(p.raw["doc"], "doc") }
        let issues = Validator.validate(doc)
        return ["errors": issues.filter { $0.severity == .error }.map { Self.problem($0, doc) },
                "warnings": issues.filter { $0.severity == .warning }.map { Self.problem($0, doc) }]
    }

    func syncNow(_ p: Params) async throws -> Any {
        let wait = try p.optBool("wait") ?? false
        let timeout = min(max(try p.optDouble("timeout") ?? 10, 0), 120)
        if store.hasErrors {
            throw ControlError(code: ControlError.validation, message: "fix the errors in your profiles before syncing",
                               details: store.errors.map { Self.problem($0, store.doc) })
        }
        model.refreshSync()
        if !model.sync.reachable, wait {
            let end = Date().addingTimeInterval(timeout)
            while !model.sync.reachable, Date() < end {
                try? await Task.sleep(nanoseconds: 250_000_000)
                model.refreshSync()
            }
        }
        guard model.sync.reachable else {
            let (state, detail) = Self.syncState(model.syncStatus)
            throw ControlError(code: wait ? ControlError.busy : ControlError.padNotConnected,
                               message: wait ? "timed out waiting for the pad"
                                             : "the pad isn't connected (auto-sync will push when it appears)",
                               details: ["state": state, "detail": detail])
        }
        model.syncNow()
        let (state, detail) = Self.syncState(model.syncStatus)
        return ["state": state, "detail": detail]
    }

    /// Restarts the pad with its CIRCUITPY drive visible (until unplugged or reset), for firmware updates.
    func padDrive() throws -> Any {
        guard model.link.connected else {
            throw ControlError(code: ControlError.padNotConnected, message: "the pad isn't connected")
        }
        guard model.link.fileTransfer else {
            throw ControlError(code: ControlError.busy, message: "the pad's drive is already shown (or its firmware is older than 2.7)")
        }
        model.link.showDrive()
        return ["drive": "shown after the pad restarts; unplug or reset it to hide the drive again"]
    }

    func padShow(_ p: Params) throws -> Any {
        let id = try p.string("profile")
        _ = try index(of: id)
        guard model.link.connected else {
            throw ControlError(code: ControlError.padNotConnected, message: "the pad isn't connected")
        }
        model.link.selectProfile(id)
        return ["shown": id]
    }

    // MARK: - Settings

    func settingsSet(_ p: Params) throws -> Any {
        let partial = try p.object("settings")
        guard var cur = Self.json(store.doc.settings) as? [String: Any] else { throw ControlError.bad("settings") }
        for (k, v) in partial {
            guard cur[k] != nil else {
                throw ControlError(code: ControlError.badParams, message: "unknown setting “\(k)”", details: Array(cur.keys).sorted())
            }
            cur[k] = v
        }
        if let m = partial["pickerMode"], !((m as? String).map(Settings.pickerModes.contains) ?? false) {
            throw Self.validationError("pickerMode must be one of \(Settings.pickerModes.joined(separator: ", "))")
        }
        let s: Settings = try Params.decode(Settings.self, cur, "settings")
        var d = store.doc
        d.settings = s
        try commit("settings.set", d)
        return Self.json(store.doc.settings)
    }

    // MARK: - Export / import

    func export(_ p: Params) throws -> Any {
        var profiles = store.doc.profiles
        if let ids = try p.stringArray("ids") {
            let missing = ids.filter { store.doc.profile(id: $0) == nil }
            if !missing.isEmpty { throw ControlError(code: ControlError.notFound, message: "no profile “\(missing[0])”", details: missing) }
            let want = Set(ids)
            profiles = profiles.filter { want.contains($0.id) }
        }
        return Self.json(ProfilesDoc(version: store.doc.version, settings: store.doc.settings, profiles: profiles))
    }

    func importDoc(_ p: Params) throws -> Any {
        guard p.has("doc") else { throw ControlError.bad("missing “doc”") }
        let incoming = try Self.decodeDoc(p.raw["doc"], "doc")
        guard !incoming.profiles.isEmpty else { throw ControlError.bad("the doc has no profiles") }
        let replace = try p.optBool("replace") ?? false
        let before = store.doc
        if replace {
            // Same id → replaced in place (its editor selection survives); new ids are appended.
            var d = before
            for var prof in incoming.profiles {
                if let i = d.profiles.firstIndex(where: { $0.id == prof.id }) { prof.uid = d.profiles[i].uid; d.profiles[i] = prof }
                else { prof.uid = UUID(); d.profiles.append(prof) }
            }
            try commit("import", d)
            return ["ids": incoming.profiles.map(\.id)]
        }
        // Like File › Import: clashing ids/names renamed, switches between them follow.
        let data = try ProfileCoding.compact(incoming)
        let uids: [UUID]
        do { uids = try store.importData(data) } catch let e as ProfileTransferError {
            switch e {
            case .invalid(let msgs):
                throw ControlError(code: ControlError.validation, message: "validation failed",
                                   details: msgs.map { ["message": $0, "severity": "error", "profile": NSNull(), "slot": NSNull()] })
            default: throw ControlError.bad(e.localizedDescription)
            }
        }
        if store.doc != before { pushUndo("import", before: before, after: store.doc) }
        let ids = uids.compactMap { u in store.doc.profiles.first { $0.uid == u }?.id }
        return ["ids": ids]
    }

    // MARK: - Undo

    func undo() -> Any {
        if let top = undoStack.last, store.doc == top.after {
            undoStack.removeLast()
            store.doc = top.before
            return ["undone": true, "method": top.method]
        }
        // The last change came from the editor: use its window's UndoManager when it's open.
        if let um = NSApp?.windows.first(where: { $0.identifier?.rawValue == "main" })?.undoManager, um.canUndo {
            let name = um.undoActionName
            um.undo()
            return ["undone": true, "method": "editor", "action": name]
        }
        return ["undone": false]
    }

    private func pushUndo(_ method: String, before: ProfilesDoc, after: ProfilesDoc) {
        undoStack.append(UndoStep(method: method, before: before, after: after))
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
    }

    // MARK: - Helpers

    /// Validates `d` against the current document and assigns it (refuses new errors).
    private func commit(_ method: String, _ d: ProfilesDoc) throws {
        let before = store.doc
        guard d != before else { return }
        let had = Set(store.errors.map(\.message))
        let new = Validator.validate(d).filter { $0.severity == .error && !had.contains($0.message) }
        if !new.isEmpty {
            throw ControlError(code: ControlError.validation, message: "validation failed: " + new[0].message
                               + (new.count > 1 ? " (and \(new.count - 1) more)" : ""),
                               details: new.map { Self.problem($0, d) })
        }
        store.doc = d
        pushUndo(method, before: before, after: store.doc)
    }

    private func index(of id: String) throws -> Int {
        guard let i = store.doc.profiles.firstIndex(where: { $0.id == id }) else {
            throw ControlError(code: ControlError.notFound, message: "no profile “\(id)”",
                               details: store.doc.profiles.map(\.id))
        }
        return i
    }

    private func problems(of id: String, severity: Issue.Severity) -> [[String: Any]] {
        guard let uid = store.doc.profile(id: id)?.uid else { return [] }
        return store.issues.filter { $0.severity == severity && $0.profileUID == uid }.map { Self.problem($0, store.doc) }
    }

    static func validationError(_ m: String) -> ControlError {
        ControlError(code: ControlError.validation, message: m,
                     details: [["message": m, "severity": "error", "profile": NSNull(), "slot": NSNull()]])
    }

    static func problem(_ i: Issue, _ doc: ProfilesDoc) -> [String: Any] {
        var slot: Any = NSNull()
        switch i.slot {
        case .key(let k)?: slot = k + 1
        case .knob?: slot = "knob"
        case nil: break
        }
        let pid = i.profileUID.flatMap { u in doc.profiles.first { $0.uid == u }?.id }
        return ["message": i.message, "severity": i.severity == .error ? "error" : "warning",
                "profile": orNull(pid), "slot": slot]
    }

    /// Codable value → JSON object (Any) for the reply.
    static func json<T: Encodable>(_ v: T) -> Any {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let d = try? e.encode(v), let o = try? JSONSerialization.jsonObject(with: d, options: [.fragmentsAllowed]) else {
            return NSNull()
        }
        return o
    }

    /// A ProfilesDoc given as a JSON object or a JSON string.
    static func decodeDoc(_ v: Any?, _ name: String) throws -> ProfilesDoc {
        if let s = v as? String {
            do { return try ProfileCoding.decode(Data(s.utf8)) } catch { throw ControlError.bad("\(name): \(Params.describe(error))") }
        }
        guard let o = v as? [String: Any] else { throw ControlError.bad("\(name) must be a profiles document object") }
        return try Params.decode(ProfilesDoc.self, o, name)
    }
}

/// nil → JSON null.
func orNull(_ v: Any?) -> Any { v ?? NSNull() }

// MARK: - Params

struct Params {
    let raw: [String: Any]

    func has(_ k: String) -> Bool { raw[k] != nil && !(raw[k] is NSNull) }

    private static func isBool(_ v: Any) -> Bool {
        (v as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
    }

    func string(_ k: String) throws -> String {
        guard let s = try optString(k) else { throw ControlError.bad("missing “\(k)”") }
        return s
    }
    func optString(_ k: String) throws -> String? {
        guard has(k) else { return nil }
        guard let s = raw[k] as? String else { throw ControlError.bad("“\(k)” must be a string") }
        return s
    }
    func int(_ k: String) throws -> Int {
        guard let i = try optInt(k) else { throw ControlError.bad("missing “\(k)”") }
        return i
    }
    func optInt(_ k: String) throws -> Int? {
        guard has(k) else { return nil }
        guard let v = raw[k], !Self.isBool(v), let n = v as? NSNumber, n.doubleValue == n.doubleValue.rounded() else {
            throw ControlError.bad("“\(k)” must be an integer")
        }
        return n.intValue
    }
    func optDouble(_ k: String) throws -> Double? {
        guard has(k) else { return nil }
        guard let v = raw[k], !Self.isBool(v), let n = v as? NSNumber else { throw ControlError.bad("“\(k)” must be a number") }
        return n.doubleValue
    }
    func optBool(_ k: String) throws -> Bool? {
        guard has(k) else { return nil }
        guard let v = raw[k], Self.isBool(v), let b = v as? Bool else { throw ControlError.bad("“\(k)” must be true or false") }
        return b
    }
    func object(_ k: String) throws -> [String: Any] {
        guard let o = try optObject(k) else { throw ControlError.bad("missing “\(k)”") }
        return o
    }
    func optObject(_ k: String) throws -> [String: Any]? {
        guard has(k) else { return nil }
        guard let o = raw[k] as? [String: Any] else { throw ControlError.bad("“\(k)” must be an object") }
        return o
    }
    func stringArray(_ k: String) throws -> [String]? {
        guard has(k) else { return nil }
        guard let a = raw[k] as? [Any], let s = a as? [String] else { throw ControlError.bad("“\(k)” must be an array of strings") }
        return s
    }

    /// Slot: 1–6 (B1..B6), "1"–"6", "B1"–"B6" or "knob".
    func slot(_ k: String) throws -> Slot {
        guard has(k), let v = raw[k] else { throw ControlError.bad("missing “\(k)”") }
        if let s = v as? String {
            let t = s.trimmingCharacters(in: .whitespaces).lowercased()
            if t == "knob" { return .knob }
            let digits = t.hasPrefix("b") ? String(t.dropFirst()) : t
            if let n = Int(digits), (1...6).contains(n) { return .key(n - 1) }
        } else if !Self.isBool(v), let n = v as? NSNumber, n.doubleValue == Double(n.intValue), (1...6).contains(n.intValue) {
            return .key(n.intValue - 1)
        }
        throw ControlError.bad("“\(k)” must be 1–6 or \"knob\"")
    }

    static func decode<T: Decodable>(_ type: T.Type, _ obj: [String: Any], _ name: String) throws -> T {
        guard JSONSerialization.isValidJSONObject(obj), let d = try? JSONSerialization.data(withJSONObject: obj) else {
            throw ControlError.bad("\(name) is not valid JSON")
        }
        do { return try JSONDecoder().decode(T.self, from: d) } catch {
            throw ControlError.bad("\(name): \(describe(error))")
        }
    }

    static func describe(_ e: Error) -> String {
        func path(_ c: DecodingError.Context) -> String {
            let p = c.codingPath.map { $0.intValue.map { "[\($0)]" } ?? "." + $0.stringValue }.joined()
            return p.isEmpty ? "" : " at \(p.hasPrefix(".") ? String(p.dropFirst()) : p)"
        }
        switch e as? DecodingError {
        case .keyNotFound(let k, let c)?: return "missing “\(k.stringValue)”\(path(c))"
        case .typeMismatch(let t, let c)?: return "expected \(t)\(path(c))"
        case .valueNotFound(let t, let c)?: return "expected \(t)\(path(c))"
        case .dataCorrupted(let c)?: return "invalid data\(path(c))"
        default: return e.localizedDescription
        }
    }
}
