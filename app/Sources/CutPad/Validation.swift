// Schema validation for profiles.json (spec/SPEC.md §2), surfaced in the editor.
import Foundation
import CutPadSystem

struct Issue: Identifiable, Hashable {
    enum Severity: Hashable { case error, warning }
    var id: String { "\(profileUID?.uuidString ?? "-")|\(slot.map { "\($0)" } ?? "-")|\(message)" }
    let severity: Severity
    let message: String
    var profileUID: UUID? = nil
    var slot: Slot? = nil
}

enum Limits {
    static let keyLabel = 6
    static let toast = 10
    static let profileName = 10
    static let knobLabel = 7
    static let profileId = 24
    static let holdName = 10
}

enum Validator {
    static let modifierAliases: Set<String> = ["CMD", "OPT", "SHIFT", "CTRL", "GUI", "ALT", "COMMAND", "OPTION", "CONTROL"]

    static func isValidId(_ s: String) -> Bool {
        !s.isEmpty && s.count <= Limits.profileId &&
            s.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }
    }

    static func validate(_ doc: ProfilesDoc) -> [Issue] {
        var out: [Issue] = []
        let ids = Set(doc.profiles.map(\.id))
        // Disabled profiles stay on the Mac only (not on the pad): references to them dangle there.
        let disabled = Set(doc.profiles.filter { !$0.enabled }.map(\.id)).subtracting(doc.profiles.filter(\.enabled).map(\.id))
        if doc.profiles.isEmpty { out.append(Issue(severity: .error, message: "There must be at least one profile.")) }
        else if doc.enabledCount == 0 {
            out.append(Issue(severity: .error, message: "Turn on at least one profile: the pad gets only profiles that are on."))
        }

        var seen: [String: Int] = [:]
        for p in doc.profiles { seen[p.id, default: 0] += 1 }

        let knownKeys = Set(KeyNames.allKeyNames).union(modifierAliases)
        let checkKeyNames = KeyNames.allKeyNames.count > 20   // skip while CutPadSystem is stubbed
        let media = Set(KeyNames.mediaCodes)
        let checkMedia = media.count > 3

        for p in doc.profiles {
            func err(_ m: String, _ slot: Slot? = nil) { out.append(Issue(severity: .error, message: m, profileUID: p.uid, slot: slot)) }
            func warn(_ m: String, _ slot: Slot? = nil) { out.append(Issue(severity: .warning, message: m, profileUID: p.uid, slot: slot)) }
            let tag = p.name.isEmpty ? p.id : p.name

            if !isValidId(p.id) { err("\(tag): id “\(p.id)” must be 1–24 chars of a–z, 0–9, -") }
            if (seen[p.id] ?? 0) > 1 { err("\(tag): id “\(p.id)” is used by more than one profile") }
            if p.name.isEmpty { err("\(p.id): name is empty") }
            if p.name.count > Limits.profileName { err("\(tag): name is longer than \(Limits.profileName) chars") }
            if hexColor(p.color) == nil { err("\(tag): colour “\(p.color)” is not #RRGGBB") }
            if p.keys.count != 6 { err("\(tag): must have exactly 6 keys (has \(p.keys.count))") }
            if p.knob.label.count > Limits.knobLabel { err("\(tag): knob label is longer than \(Limits.knobLabel) chars", .knob) }
            if !Profile.pickerModes.contains(p.picker) {
                err("\(tag): knob picker “\(p.picker)” must be one of \(Profile.pickerModes.joined(separator: ", "))")
            } else if p.enabled, p.picker == "app", p.apps.isEmpty {
                warn("\(tag): knob picker is “only in its apps” but it has no apps, so the picker never lists it")
            }

            func checkAction(_ a: Action?, _ where_: String, _ slot: Slot?) {
                guard let a else { return }
                switch a {
                case .keys(let ks):
                    if ks.isEmpty { warn("\(tag) \(where_): shortcut is empty", slot) }
                    if checkKeyNames {
                        for k in ks where !knownKeys.contains(k) { err("\(tag) \(where_): unknown key name \(k)", slot) }
                    }
                case .media(let m):
                    if checkMedia && !media.contains(m) { err("\(tag) \(where_): unknown media code \(m)", slot) }
                case .text(let t):
                    if t.unicodeScalars.contains(where: { !$0.isASCII }) { warn("\(tag) \(where_): text has non-ASCII characters (device types US ASCII only)", slot) }
                case .profile(let to):
                    if to != "next" && to != "prev" && !ids.contains(to) { err("\(tag) \(where_): switches to unknown profile “\(to)”", slot) }
                    else if p.enabled, disabled.contains(to) {
                        warn("\(tag) \(where_): switches to “\(to)”, which is disabled, so it isn't on the pad", slot)
                    }
                case .multi(let steps, let delay):
                    if let d = delay, d < 0 || d > 10_000 { err("\(tag) \(where_): step delay must be 0–10000 ms", slot) }
                    for (i, s) in steps.enumerated() { checkAction(s, "\(where_) step \(i + 1)", slot) }
                case .host(let h, let arg):
                    if h.isEmpty { err("\(tag) \(where_): Mac action not chosen", slot) }
                    if let entry = HostActionRunner.catalog.first(where: { $0.id == h }) {
                        if entry.needsArg, (arg ?? "").isEmpty { warn("\(tag) \(where_): \(entry.title) needs a value", slot) }
                    } else if !h.isEmpty {
                        warn("\(tag) \(where_): unknown Mac action “\(h)”", slot)
                    }
                case .unknown: warn("\(tag) \(where_): unknown action type (kept as-is)", slot)
                case .none, .shuttle: break
                }
            }

            checkAction(p.onEnter, "on enter", nil)
            checkAction(p.knob.turn.left, "knob left", .knob)
            checkAction(p.knob.turn.right, "knob right", .knob)
            checkAction(p.knob.turn.fastLeft, "knob fast left", .knob)
            checkAction(p.knob.turn.fastRight, "knob fast right", .knob)
            checkAction(p.knob.press, "knob press", .knob)
            checkAction(p.knob.doublePress, "knob double-press", .knob)

            for (i, k) in p.keys.enumerated() {
                let s = Slot.key(i), n = "B\(i + 1)"
                if k.label.count > Limits.keyLabel { err("\(tag) \(n): label is longer than \(Limits.keyLabel) chars", s) }
                if k.toast.count > Limits.toast { err("\(tag) \(n): toast is longer than \(Limits.toast) chars", s) }
                if let b = k.bind, Bind(rawValue: b) == nil { err("\(tag) \(n): unknown bind “\(b)”", s) }
                checkAction(k.tap, "\(n) tap", s)
                if let h = k.hold {
                    if h.name.count > Limits.holdName { warn("\(tag) \(n): hold name is longer than \(Limits.holdName) chars", s) }
                    checkAction(h.left, "\(n) hold left", s)
                    checkAction(h.right, "\(n) hold right", s)
                }
                if let d = k.double {
                    if k.confirm { err("\(tag) \(n): has a double-click action and “require double tap”; confirm already uses double tap, so turn one off", s) }
                    checkAction(d, "\(n) double-click", s)
                }
                if k.doubleToast.count > Limits.toast { err("\(tag) \(n): double-click toast is longer than \(Limits.toast) chars", s) }
            }
        }

        let s = doc.settings
        if !ids.contains(s.fallbackProfile) { out.append(Issue(severity: .error, message: "Settings: fallback profile “\(s.fallbackProfile)” doesn't exist")) }
        else if disabled.contains(s.fallbackProfile) {
            out.append(Issue(severity: .error, message: "Settings: fallback profile “\(s.fallbackProfile)” is disabled, so it isn't on the pad; turn it on or pick another"))
        }
        if !ids.contains(s.meetingDefault) { out.append(Issue(severity: .warning, message: "Settings: default meeting profile “\(s.meetingDefault)” doesn't exist")) }
        else if disabled.contains(s.meetingDefault) {
            out.append(Issue(severity: .warning, message: "Settings: default meeting profile “\(s.meetingDefault)” is disabled, so it isn't on the pad"))
        }
        for (host, pid) in s.meetingUrls.sorted(by: { $0.key < $1.key }) {
            if !ids.contains(pid) { out.append(Issue(severity: .warning, message: "Settings: meeting URL \(host) → unknown profile “\(pid)”")) }
            else if disabled.contains(pid) {
                out.append(Issue(severity: .warning, message: "Settings: meeting URL \(host) → “\(pid)”, which is disabled, so it isn't on the pad"))
            }
        }
        if !Settings.pickerModes.contains(s.pickerMode) {
            out.append(Issue(severity: .error, message: "Settings: pickerMode “\(s.pickerMode)” must be one of \(Settings.pickerModes.joined(separator: ", "))"))
        }
        if !(0...1).contains(s.brightness) { out.append(Issue(severity: .error, message: "Settings: brightness must be 0…1")) }
        func settingErr(_ m: String) { out.append(Issue(severity: .error, message: "Settings: " + m)) }
        if !Settings.doubleTapRange.contains(s.doubleTapMs) {
            settingErr("doubleTapMs must be \(Settings.doubleTapRange.lowerBound)…\(Settings.doubleTapRange.upperBound) ms")
        }
        if !Settings.screenDimRange.contains(s.screenDimSec) { settingErr("screenDimSec must be 0…3600 seconds") }
        if !Settings.screenSleepRange.contains(s.screenSleepSec) { settingErr("screenSleepSec must be 0…7200 seconds") }
        if !Settings.screenOffRange.contains(s.screenOffSec) { settingErr("screenOffSec must be 0…86400 seconds") }
        if !Settings.screenSavers.contains(s.screenSaver) {
            settingErr("screenSaver “\(s.screenSaver)” must be one of \(Settings.screenSavers.joined(separator: ", "))")
        }
        if !Settings.screenSavers.contains(s.macSleepScreen) {
            settingErr("macSleepScreen “\(s.macSleepScreen)” must be one of \(Settings.screenSavers.joined(separator: ", "))")
        }
        // Timers run independently on the pad, so an out-of-order pair just means one step is skipped.
        if s.screenDimSec > 0, s.screenSleepSec > 0, s.screenDimSec > s.screenSleepSec {
            out.append(Issue(severity: .warning, message: "Settings: screen dims after it sleeps (dim \(s.screenDimSec) s > sleep \(s.screenSleepSec) s)"))
        }
        if s.screenSleepSec > 0, s.screenOffSec > 0, s.screenSleepSec > s.screenOffSec {
            out.append(Issue(severity: .warning, message: "Settings: screen turns off before the screensaver starts (sleep \(s.screenSleepSec) s > off \(s.screenOffSec) s)"))
        }
        return out
    }
}

/// "#RRGGBB" -> (r,g,b) 0...1
func hexColor(_ s: String) -> (Double, Double, Double)? {
    var h = s.trimmingCharacters(in: .whitespaces)
    guard h.hasPrefix("#") else { return nil }
    h.removeFirst()
    guard h.count == 6, let v = UInt32(h, radix: 16) else { return nil }
    return (Double((v >> 16) & 0xFF) / 255, Double((v >> 8) & 0xFF) / 255, Double(v & 0xFF) / 255)
}
