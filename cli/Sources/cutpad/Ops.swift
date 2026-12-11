// Operations shared by the CLI and the MCP server: thin wrappers over the §9 methods plus
// the friendly bits (slot names, app name lookup, building keys and knobs from flags).
import Foundation

enum Slot {
    /// "1"…"6", "b1"…"b6" or "knob" → the §9 slot value (Int or "knob").
    static func parse(_ s: String) throws -> JSON {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        if t == "knob" || t == "k" || t == "encoder" { return "knob" }
        let digits = t.hasPrefix("b") ? String(t.dropFirst()) : t
        if let n = Int(digits), (1...6).contains(n) { return JSON(n) }
        throw UsageError(message: "bad slot '\(s)': use 1-6 (row-major: 1 2 3 / 4 5 6) or knob")
    }
    static func parse(_ j: JSON) throws -> JSON {
        if let n = j.int { return try parse(String(n)) }
        if let s = j.string { return try parse(s) }
        throw UsageError(message: "slot must be 1-6 or \"knob\"")
    }
}

/// How to change a key's hold (hold key + turn knob = scrub).
enum HoldEdit {
    case remove
    case set(name: String?, left: JSON?, right: JSON?)
}

struct KeyEdit {
    var profile: String
    var slot: JSON
    var preset: String? = nil
    var tap: JSON? = nil          // new tap action (from shortcut/media/text/…)
    var keyJSON: JSON? = nil      // full Key JSON
    var label: String? = nil
    var toast: String? = nil
    var hold: HoldEdit? = nil
    var confirm: Bool? = nil
    var bind: String?? = nil      // .some(nil) = clear
    var double: JSON?? = nil      // double-click action; .some(nil) = remove
    var doubleToast: String? = nil

    var hasStructural: Bool { hold != nil || confirm != nil || bind != nil || double != nil || doubleToast != nil }
}

struct KnobEdit {
    var profile: String
    var preset: String? = nil
    var knobJSON: JSON? = nil
    var label: String? = nil
    var left: JSON? = nil
    var right: JSON? = nil
    var fastLeft: JSON?? = nil    // .some(.null) clears
    var fastRight: JSON?? = nil
    var press: JSON? = nil
    var doublePress: JSON?? = nil // double-press action; .some(nil) = remove

    var hasParts: Bool { left != nil || right != nil || fastLeft != nil || fastRight != nil || press != nil || doublePress != nil }
}

final class Ops {
    let client: ControlClient
    init(client: ControlClient) { self.client = client }

    func call(_ m: String, _ p: JSON? = nil) throws -> JSON { try client.call(m, p) }

    // MARK: Apps

    /// Bundle ID for a bundle ID, an .app path or an app name (looked up with apps.list).
    func resolveApp(_ s: String) throws -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { throw UsageError(message: "empty app name") }
        if t.hasSuffix(".app") && !t.contains("/") { return try resolveApp(String(t.dropLast(4))) }
        if t.hasSuffix(".app") || t.hasPrefix("/") || t.hasPrefix("~") {
            if let id = Bundle(path: (t as NSString).expandingTildeInPath)?.bundleIdentifier { return id }
            throw UsageError(message: "no app bundle at \(t)")
        }
        if t.contains("."), !t.contains(" ") { return t }
        let res = try call("apps.list", .object([("query", JSON(t)), ("limit", JSON(20))]))
        let apps = res.array ?? []
        func name(_ a: JSON) -> String { a["name"]?.string ?? "" }
        if let exact = apps.first(where: { name($0).caseInsensitiveCompare(t) == .orderedSame }),
           let id = exact["bundleID"]?.string { return id }
        if apps.count == 1, let id = apps[0]["bundleID"]?.string { return id }
        if apps.isEmpty {
            throw ControlError(code: ControlError.notFound,
                               message: "no installed app matches '\(t)'. Pass its bundle ID instead (cutpad apps <query> lists apps).")
        }
        let list = apps.prefix(8).map { "\(name($0)) (\($0["bundleID"]?.string ?? "?"))" }.joined(separator: ", ")
        throw ControlError(code: ControlError.notFound,
                           message: "'\(t)' matches several apps: \(list). Use the exact name or bundle ID.")
    }

    func parseAction(_ spec: String) throws -> JSON {
        try ActionSpec.parse(spec, resolveApp: { try self.resolveApp($0) })
    }

    // MARK: Keys

    func getSlot(_ profile: String, _ slot: JSON) throws -> JSON {
        try call("slots.get", .object([("profile", JSON(profile)), ("slot", slot)]))
    }

    private func setParams(_ profile: String, _ slot: JSON, _ extra: [(String, JSON)]) -> JSON {
        .object([("profile", JSON(profile)), ("slot", slot)] + extra)
    }

    private func labelParams(_ label: String?, _ toast: String?) -> [(String, JSON)] {
        var p: [(String, JSON)] = []
        if let l = label { p.append(("label", JSON(l.uppercased()))) }
        if let t = toast { p.append(("toast", JSON(t.uppercased()))) }
        return p
    }

    /// A double action of type none means "no double action": store null so single taps stay instant.
    static func doubleAction(_ a: JSON?) -> JSON? {
        guard let a, !a.isNull, a["type"]?.string != "none" else { return nil }
        return a
    }

    private func applyStructural(_ key: inout JSON, _ e: KeyEdit) throws {
        switch e.hold {
        case .remove?: key["hold"] = .null
        case let .set(name, left, right)?:
            var h = key["hold"].flatMap { $0.isNull ? nil : $0 } ?? .object([("name", "SCRUB"), ("left", ActionSpec.none), ("right", ActionSpec.none)])
            if let n = name { h["name"] = JSON(n.uppercased()) }
            if let l = left { h["left"] = l }
            if let r = right { h["right"] = r }
            key["hold"] = h
        case nil: break
        }
        if let c = e.confirm { key["confirm"] = JSON(c) }
        if let b = e.bind { key["bind"] = b.map { JSON.string($0) } ?? .null }
        if let d = e.double {
            key["double"] = d ?? .null
            if d == nil { key["doubleToast"] = "" }
        }
        if let t = e.doubleToast { key["doubleToast"] = JSON(t.uppercased()) }
        if let d = key["double"], !d.isNull, key["confirm"]?.bool == true {
            throw UsageError(message: "this key needs a double tap to confirm, so it can't also have a double-click action: "
                             + "drop the confirm (--no-confirm / confirm:false) or the double action (--no-double)")
        }
    }

    /// Applies a key edit; returns the new Key JSON.
    func setKey(_ e: KeyEdit) throws -> JSON {
        if e.slot == "knob" { throw UsageError(message: "use knob settings for the knob slot") }
        let sources = [e.preset != nil, e.tap != nil, e.keyJSON != nil].filter { $0 }.count
        guard sources <= 1 else { throw UsageError(message: "give only one of preset, an action, or key JSON") }
        var result: JSON
        if let preset = e.preset {
            result = try call("slots.set", setParams(e.profile, e.slot, [("preset", JSON(preset))] + labelParams(e.label, e.toast)))
        } else if let k = e.keyJSON {
            // A label inside the key JSON counts as given, so the app doesn't replace it with a suggestion.
            let label = e.label ?? k["label"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            let toast = e.toast ?? (label != nil ? k["toast"]?.string : nil)
            result = try call("slots.set", setParams(e.profile, e.slot, [("key", k)] + labelParams(label, toast)))
        } else if let tap = e.tap {
            let current = try getSlot(e.profile, e.slot)
            var key: JSON = .object([("label", ""), ("toast", ""), ("tap", tap), ("hold", .null),
                                     ("confirm", false), ("bind", .null), ("double", .null), ("doubleToast", "")])
            if current["tap"] == tap {   // same action: keep its label, toast and extras
                key = current
            }
            try applyStructural(&key, e)
            return try call("slots.set", setParams(e.profile, e.slot, [("key", key)] + labelParams(e.label, e.toast)))
        } else if e.hasStructural {
            var key = try getSlot(e.profile, e.slot)
            try applyStructural(&key, e)
            return try call("slots.set", setParams(e.profile, e.slot, [("key", key)] + labelParams(e.label, e.toast)))
        } else if e.label != nil || e.toast != nil {
            return try call("slots.set", setParams(e.profile, e.slot, labelParams(e.label, e.toast)))
        } else {
            throw UsageError(message: "nothing to set: give a preset, an action (shortcut, media, text, open app/url, shell), key JSON, label or toast")
        }
        if e.hasStructural {
            if result.isNull || result["tap"] == nil { result = try getSlot(e.profile, e.slot) }
            try applyStructural(&result, e)
            result = try call("slots.set", setParams(e.profile, e.slot, [("key", result)]))
        }
        return result
    }

    /// Applies a knob edit; returns the new Knob JSON.
    func setKnob(_ e: KnobEdit) throws -> JSON {
        let sources = [e.preset != nil, e.knobJSON != nil].filter { $0 }.count
        guard sources <= 1 else { throw UsageError(message: "give either a knob preset or knob JSON, not both") }
        var result: JSON
        let slot: JSON = "knob"
        let label = e.label.map { [("label", JSON($0.uppercased()))] } ?? []
        if let p = e.preset {
            result = try call("slots.set", setParams(e.profile, slot, [("preset", JSON(p))] + label))
        } else if let k = e.knobJSON {
            result = try call("slots.set", setParams(e.profile, slot, [("knob", k)] + label))
        } else if e.hasParts {
            var knob = try getSlot(e.profile, slot)
            applyParts(&knob, e)
            return try call("slots.set", setParams(e.profile, slot, [("knob", knob)] + label))
        } else if !label.isEmpty {
            return try call("slots.set", setParams(e.profile, slot, label))
        } else {
            throw UsageError(message: "nothing to set: give a knob preset, knob JSON, a label or turn/press actions")
        }
        if e.hasParts {
            if result.isNull || result["turn"] == nil { result = try getSlot(e.profile, slot) }
            applyParts(&result, e)
            result = try call("slots.set", setParams(e.profile, slot, [("knob", result)]))
        }
        return result
    }

    private func applyParts(_ knob: inout JSON, _ e: KnobEdit) {
        var turn = knob["turn"].flatMap { $0.isNull ? nil : $0 }
            ?? .object([("left", ActionSpec.none), ("right", ActionSpec.none), ("fastLeft", .null), ("fastRight", .null)])
        if let l = e.left { turn["left"] = l }
        if let r = e.right { turn["right"] = r }
        if let fl = e.fastLeft { turn["fastLeft"] = fl ?? .null }
        if let fr = e.fastRight { turn["fastRight"] = fr ?? .null }
        knob["turn"] = turn
        if let p = e.press { knob["press"] = p }
        if let d = e.doublePress { knob["doublePress"] = d ?? .null }
    }

    // MARK: Profiles

    /// Applies enabled/picker to a Profile JSON object. Defaults (enabled true, picker auto) are
    /// written out explicitly; the app drops them again when it saves (omit-when-default).
    static func applyProfileFlags(_ prof: inout JSON, enabled: Bool?, picker: String?) throws {
        if let e = enabled { prof["enabled"] = JSON(e) }
        if let p = picker { prof["picker"] = JSON(try ProfileFlags.picker(p)) }
    }

    /// Turns a profile on/off for the pad and/or sets its knob-picker mode; returns the profiles.put result.
    func setProfileFlags(_ id: String, enabled: Bool?, picker: String?) throws -> JSON {
        var prof = try call("profiles.get", .object([("id", JSON(id))]))
        try Ops.applyProfileFlags(&prof, enabled: enabled, picker: picker)
        return try call("profiles.put", .object([("profile", prof)]))
    }

    /// profiles.create may ignore enabled/picker (older app): apply them with a put if they didn't stick.
    static func ensureCreateFlags(_ ops: Ops, id: String, enabled: Bool?, picker: String?) throws {
        guard enabled != nil || picker != nil else { return }
        let prof = try ops.call("profiles.get", .object([("id", JSON(id))]))
        let okE = enabled.map { ProfileFlags.enabled(prof) == $0 } ?? true
        let okP = picker.map { ProfileFlags.picker(prof) == $0 } ?? true
        if !okE || !okP { _ = try ops.setProfileFlags(id, enabled: enabled, picker: picker) }
    }

    // MARK: Files

    static func readInput(_ path: String) throws -> JSON {
        let data: Data
        if path == "-" {
            data = FileHandle.standardInput.readDataToEndOfFile()
        } else {
            let url = URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            do { data = try Data(contentsOf: url) } catch {
                throw UsageError(message: "can't read \(path): \(error.localizedDescription)")
            }
        }
        do { return try JSON.parse(data) } catch { throw UsageError(message: "\(path): \(error)") }
    }
}

/// Per-profile `enabled` (on the pad or kept on the Mac only) and `picker` (when the profile is
/// listed in the knob hold+turn picker). Both are omitted from JSON when default, so read them
/// through these helpers.
enum ProfileFlags {
    static let pickers = ["auto", "always", "app", "never"]

    static func enabled(_ p: JSON) -> Bool { p["enabled"]?.bool ?? true }
    static func picker(_ p: JSON) -> String { p["picker"]?.string ?? "auto" }

    /// "auto" shown with what it resolves to: always for manual profiles, app for app-bound ones.
    static func pickerText(_ p: JSON) -> String {
        let m = picker(p)
        guard m == "auto" else { return m }
        if let eff = p["pickerEffective"]?.string { return "auto (\(eff))" }
        let apps = p["apps"]?.array ?? []
        return apps.isEmpty ? "auto (always)" : "auto (app)"
    }

    static func picker(_ s: String) throws -> String {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces)
        guard pickers.contains(t) else {
            throw UsageError(message: "picker must be auto, always, app or never, got '\(s)'")
        }
        return t
    }
}

/// Global settings: typed checks for the keys the CLI knows, so `key=value` text and MCP JSON
/// both reach the app as the right JSON type with a helpful message when a value is off.
/// Unknown keys pass through unchanged (the app validates them).
enum Settings {
    static let pickerModes = ["smart", "all"]
    static let screenSavers = ["snake", "bounce", "stars", "life", "matrix", "pong", "lines", "fireworks", "about", "cycle", "off"]
    static let bools: Set<String> = ["autoMeeting", "bootAnimation", "ledSleep"]
    /// Integer settings and their allowed ranges (seconds for the screen timers, 0 = never; ms for doubleTapMs).
    static let ints: [String: ClosedRange<Int>] = [
        "screenDimSec": 0...3600, "screenSleepSec": 0...7200, "screenOffSec": 0...86400,
        "doubleTapMs": 150...800,
    ]

    /// Parse one `key=value` argument from the CLI.
    static func parsePair(_ kv: String) throws -> (String, JSON) {
        guard let eq = kv.firstIndex(of: "=") else { throw UsageError(message: "expected key=value, got '\(kv)'") }
        let k = String(kv[..<eq]).trimmingCharacters(in: .whitespaces)
        let v = String(kv[kv.index(after: eq)...])
        guard !k.isEmpty else { throw UsageError(message: "expected key=value, got '\(kv)'") }
        return (k, try normalize(k, (try? JSON.parse(v)) ?? JSON(v)))
    }

    /// Normalize every field of a partial settings object.
    static func normalize(_ s: JSON) throws -> JSON {
        guard let kv = s.object else { throw UsageError(message: "settings must be a JSON object") }
        return .object(try kv.map { ($0.0, try normalize($0.0, $0.1)) })
    }

    static func normalize(_ key: String, _ v: JSON) throws -> JSON {
        if bools.contains(key) {
            if let b = v.bool { return JSON(b) }
            switch v.text.lowercased() {
            case "true", "yes", "on", "1": return JSON(true)
            case "false", "no", "off", "0": return JSON(false)
            default: throw UsageError(message: "\(key) must be true or false, got '\(v.text)'")
            }
        }
        if let range = ints[key] {
            let unit = key.hasSuffix("Ms") ? "milliseconds" : "seconds (0 = never)"
            let n = v.int ?? v.string.flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
            guard let n else { throw UsageError(message: "\(key) must be a whole number of \(unit), got '\(v.text)'") }
            guard range.contains(n) else {
                throw UsageError(message: "\(key) must be \(range.lowerBound)-\(range.upperBound) \(unit), got \(n)")
            }
            return JSON(n)
        }
        if key == "screenSaver" || key == "macSleepScreen" {
            let name = v.text.lowercased().trimmingCharacters(in: .whitespaces)
            guard v.string != nil, screenSavers.contains(name) else {
                throw UsageError(message: "\(key) must be one of \(screenSavers.joined(separator: ", ")) (off = screen off while asleep), got '\(v.text)'")
            }
            return JSON(name)
        }
        if key == "pickerMode" {
            let m = v.text.lowercased().trimmingCharacters(in: .whitespaces)
            guard v.string != nil, pickerModes.contains(m) else {
                throw UsageError(message: "pickerMode must be smart (only profiles that fit the frontmost app) or all, got '\(v.text)'")
            }
            return JSON(m)
        }
        if key == "brightness", let x = v.number, !(0...1).contains(x) {
            throw UsageError(message: "brightness must be 0-1, got \(v.text)")
        }
        return v
    }
}
