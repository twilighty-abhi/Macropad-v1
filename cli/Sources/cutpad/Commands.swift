// The `cutpad` subcommands: argument parsing, help text and one runner per command.
import Foundation

let cliVersion = "2.0.0"

struct Args {
    var pos: [String] = []
    var opts: [String: [String]] = [:]
    var flags: Set<String> = []
    func value(_ n: String) -> String? { opts[n]?.last }
    func values(_ n: String) -> [String] { opts[n] ?? [] }
    func has(_ f: String) -> Bool { flags.contains(f) }
}

struct Command {
    let path: [String]
    let usage: String          // after "cutpad "
    let summary: String
    var details: String = ""
    var values: [String] = []
    var flags: [String] = []
    var acceptsJSONValue = false   // `--json '{…}'` is a value here, bare `--json` the output flag
    var minPos = 0
    var maxPos = 0                 // -1 = unlimited
    let run: (Args, Context) throws -> Void

    var name: String { path.joined(separator: " ") }

    func help() -> String {
        var s = "usage: cutpad \(usage)\n\n\(summary)\n"
        if !details.isEmpty { s += "\n\(details)\n" }
        s += "\nGlobal: --json (machine-readable output), --help\n"
        return s
    }

    func parse(_ tokens: [String]) throws -> Args {
        var a = Args()
        var i = 0
        var onlyPos = false
        while i < tokens.count {
            let t = tokens[i]; i += 1
            if onlyPos { a.pos.append(t); continue }
            if t == "--" { onlyPos = true; continue }
            if t == "-h" { a.flags.insert("help"); continue }
            if t.hasPrefix("--") {
                var name = String(t.dropFirst(2))
                var inline: String? = nil
                if let eq = name.firstIndex(of: "=") {
                    inline = String(name[name.index(after: eq)...])
                    name = String(name[..<eq])
                }
                if name == "json" {
                    if acceptsJSONValue {
                        if let v = inline { a.opts["json-value", default: []].append(v); continue }
                        if i < tokens.count, let f = tokens[i].trimmingCharacters(in: .whitespaces).first, f == "{" || f == "[" {
                            a.opts["json-value", default: []].append(tokens[i]); i += 1; continue
                        }
                    }
                    a.flags.insert("json"); continue
                }
                if name == "help" { a.flags.insert("help"); continue }
                if flags.contains(name) {
                    if inline != nil { throw UsageError(message: "--\(name) takes no value") }
                    a.flags.insert(name); continue
                }
                if values.contains(name) {
                    if let v = inline { a.opts[name, default: []].append(v); continue }
                    guard i < tokens.count else { throw UsageError(message: "--\(name) needs a value") }
                    a.opts[name, default: []].append(tokens[i]); i += 1; continue
                }
                throw UsageError(message: "unknown option --\(name) for 'cutpad \(self.name)'")
            }
            if t.count == 2, t.hasPrefix("-"), values.contains(String(t.dropFirst())) {
                guard i < tokens.count else { throw UsageError(message: "\(t) needs a value") }
                a.opts[String(t.dropFirst()), default: []].append(tokens[i]); i += 1; continue
            }
            if t.hasPrefix("-"), t.count > 1, !(t.dropFirst().first?.isNumber ?? false) {
                throw UsageError(message: "unknown option \(t) for 'cutpad \(self.name)'")
            }
            a.pos.append(t)
        }
        if a.has("help") { return a }
        if a.pos.count < minPos || (maxPos >= 0 && a.pos.count > maxPos) {
            throw UsageError(message: "usage: cutpad \(usage)")
        }
        return a
    }
}

final class Context {
    let json: Bool
    private var _ops: Ops?
    init(json: Bool) { self.json = json }
    var ops: Ops {
        if let o = _ops { return o }
        let o = Ops(client: ControlClient())
        _ops = o
        return o
    }
    func call(_ m: String, _ p: JSON? = nil) throws -> JSON { try ops.call(m, p) }

    func out(_ s: String) { Out.write(s + "\n") }
    func err(_ s: String) { Out.write(s + "\n", fd: STDERR_FILENO) }

    /// Prints the JSON result with --json, else the human rendering.
    func emit(_ j: JSON, _ human: @autoclosure () -> String) {
        out(json ? j.serialized(pretty: true) : human())
    }
}

// MARK: - Command table

enum Commands {
    static let all: [Command] = [
        Command(path: ["status"], usage: "status", summary: "Show the app, pad, sync and meeting state.",
                details: "Example:\n  cutpad status\n  cutpad status --json") { _, c in
            let r = try c.call("status")
            c.emit(r, Render.status(r))
        },

        Command(path: ["profiles"], usage: "profiles [list]", summary: "List profiles in pad order.",
                details: "# is the 0-based index used by `cutpad profile move`. ENABLED off = kept on the Mac, not sent to the pad.\n"
                    + "PICKER = when it shows in the knob hold+turn picker (auto, always, app, never; see `cutpad profile set --help`).\n"
                    + "SYNCED yes = the pad's copy matches.\n\nExample:\n  cutpad profiles", maxPos: 1) { a, c in
            if let s = a.pos.first, s != "list" { throw UsageError(message: "unknown subcommand 'profiles \(s)'") }
            let r = try c.call("profiles.list")
            c.emit(r, Render.profilesTable(r))
        },

        Command(path: ["profile", "show"], usage: "profile show <id>",
                summary: "Show a profile as the pad's 3×2 grid, with every key's action.",
                details: "Marks under a label: ~NAME hold+turn scrub, x2 double tap to fire (confirm), +x2 double-click action, @bind live label.\n\n"
                    + "Example:\n  cutpad profile show desktop\n  cutpad profile show desktop --json > desktop.json",
                minPos: 1, maxPos: 1) { a, c in
            let r = try c.call("profiles.get", .object([("id", JSON(a.pos[0]))]))
            c.emit(r, Render.profile(r))
        },

        Command(path: ["profile", "create"], usage: "profile create <name> [--app <bundleID|App Name>]… [--template <id>] [--copy <id>] [--id <id>] [--disabled] [--picker auto|always|app|never]",
                summary: "Create a profile. The id is derived from the name unless --id is given.",
                details: """
                    --app may repeat; the profile is auto-selected when one of those apps is frontmost.
                    Templates: cutpad presets --kind template (e.g. template.meeting, template.coding).
                    Names are ≤10 characters (shown in the OLED header).
                    --disabled keeps the profile on the Mac only (not sent to the pad) until `profile set <id> --enable`.
                    --picker sets when it shows in the knob hold+turn picker (see `cutpad profile set --help`).

                    Examples:
                      cutpad profile create FIGMA --app Figma --template template.generic-app
                      cutpad profile create CALLS --copy meet
                      cutpad profile create DRAFT --template template.coding --disabled
                    """,
                values: ["app", "template", "copy", "id", "picker"], flags: ["disabled"], minPos: 1, maxPos: 1) { a, c in
            let picker = try a.value("picker").map { try ProfileFlags.picker($0) }
            let enabled: Bool? = a.has("disabled") ? false : nil
            var p: [(String, JSON)] = [("name", JSON(a.pos[0].uppercased()))]
            let apps = try a.values("app").map { try c.ops.resolveApp($0) }
            if !apps.isEmpty { p.append(("apps", .array(apps.map { JSON.string($0) }))) }
            if let t = a.value("template") { p.append(("template", JSON(t))) }
            if let cp = a.value("copy") { p.append(("copyFrom", JSON(cp))) }
            if let id = a.value("id") { p.append(("id", JSON(id))) }
            if let e = enabled { p.append(("enabled", JSON(e))) }
            if let pk = picker { p.append(("picker", JSON(pk))) }
            let r = try c.call("profiles.create", .object(p))
            let id = r["id"]?.string ?? "?"
            try Ops.ensureCreateFlags(c.ops, id: id, enabled: enabled, picker: picker)
            if c.json { c.emit(r, ""); return }
            c.out("Created profile \(id).")
            if let prof = try? c.call("profiles.get", .object([("id", JSON(id))])) { c.out(Render.profile(prof)) }
        },

        Command(path: ["profile", "set"], usage: "profile set <id> [--app <app>]… [--add-app <app>] [--remove-app <app>] [--no-apps] [--color #RRGGBB] [--on-enter <action>] [--enable|--disable] [--picker auto|always|app|never]",
                summary: "Change a profile's apps, colour, on-enter action, whether it is on the pad, and its knob-picker mode.",
                details: """
                    --app replaces the app list; --add-app / --remove-app edit it; --no-apps makes the profile manual-only.
                    Apps are bundle-ID prefixes; app names are looked up among installed apps.
                    --disable keeps the profile on the Mac but leaves it off the pad (it is not sent on sync);
                    --enable puts it back. At least one profile, and the fallback profile, must stay enabled.
                    --picker: when the profile is listed in the knob hold+turn picker (with settings pickerMode=smart):
                      auto    always for manual profiles (no apps), app for app-bound ones (default)
                      always  always listed
                      app     only while one of its apps is frontmost
                      never   never listed (still reachable by profile actions, meetings and app auto-select)
                    The profile on screen is always listed. Run `cutpad sync` to apply.

                    Examples:
                      cutpad profile set code --add-app com.todesktop.230313mzl4w4u92
                      cutpad profile set meet --color "#00FF00"
                      cutpad profile set figma --disable
                      cutpad profile set launch --picker always
                    """,
                values: ["app", "add-app", "remove-app", "color", "on-enter", "picker"], flags: ["no-apps", "enable", "disable"], minPos: 1, maxPos: 1) { a, c in
            if a.has("enable") && a.has("disable") { throw UsageError(message: "give --enable or --disable, not both") }
            let enabled: Bool? = a.has("enable") ? true : a.has("disable") ? false : nil
            let picker = try a.value("picker").map { try ProfileFlags.picker($0) }
            var prof = try c.call("profiles.get", .object([("id", JSON(a.pos[0]))]))
            var apps = prof["apps"]?.array?.compactMap { $0.string } ?? []
            if a.has("no-apps") { apps = [] }
            if !a.values("app").isEmpty { apps = try a.values("app").map { try c.ops.resolveApp($0) } }
            for x in a.values("add-app") { let id = try c.ops.resolveApp(x); if !apps.contains(id) { apps.append(id) } }
            for x in a.values("remove-app") { let id = try c.ops.resolveApp(x); apps.removeAll { $0 == id } }
            prof["apps"] = .array(apps.map { JSON.string($0) })
            if let col = a.value("color") { prof["color"] = JSON(col.hasPrefix("#") ? col.uppercased() : "#" + col.uppercased()) }
            if let oe = a.value("on-enter") { prof["onEnter"] = oe == "none" ? .null : try c.ops.parseAction(oe) }
            try Ops.applyProfileFlags(&prof, enabled: enabled, picker: picker)
            let r = try c.call("profiles.put", .object([("profile", prof)]))
            var msg = "Updated \(r["id"]?.string ?? a.pos[0])."
            if let e = enabled { msg += e ? " Enabled: it goes to the pad on the next sync." : " Disabled: kept on the Mac, left off the pad on the next sync." }
            if let pk = picker { msg += " Knob picker: \(pk)." }
            c.emit(r, msg + warnings(r))
        },

        Command(path: ["profile", "put"], usage: "profile put <file.json|->",
                summary: "Create or replace a whole profile from JSON (spec §2 Profile; matched by its id).",
                details: "Example:\n  cutpad profile show code --json > code.json   # edit it, then:\n  cutpad profile put code.json",
                minPos: 1, maxPos: 1) { a, c in
            var prof = try Ops.readInput(a.pos[0])
            if prof["profile"] != nil && prof["keys"] == nil { prof = prof["profile"]! }
            let r = try c.call("profiles.put", .object([("profile", prof)]))
            c.emit(r, "Saved \(r["id"]?.string ?? "profile")." + warnings(r))
        },

        Command(path: ["profile", "delete"], usage: "profile delete <id>", summary: "Delete a profile (undo with `cutpad undo`).",
                details: "Example:\n  cutpad profile delete calls", minPos: 1, maxPos: 1) { a, c in
            let r = try c.call("profiles.delete", .object([("id", JSON(a.pos[0]))]))
            c.emit(r, "Deleted \(a.pos[0]).")
        },

        Command(path: ["profile", "rename"], usage: "profile rename <id> [--name NAME] [--id NEW_ID]",
                summary: "Rename a profile's display name and/or id (references to the old id are updated).",
                details: "Example:\n  cutpad profile rename calls --name MEETING --id meeting", values: ["name", "id"], minPos: 1, maxPos: 1) { a, c in
            guard a.value("name") != nil || a.value("id") != nil else { throw UsageError(message: "give --name and/or --id") }
            var p: [(String, JSON)] = [("id", JSON(a.pos[0]))]
            if let n = a.value("name") { p.append(("name", JSON(n.uppercased()))) }
            if let n = a.value("id") { p.append(("newId", JSON(n))) }
            let r = try c.call("profiles.rename", .object(p))
            c.emit(r, "Renamed: now \(r["id"]?.string ?? "?").")
        },

        Command(path: ["profile", "move"], usage: "profile move <id> <index>",
                summary: "Move a profile to a 0-based position in the list (the pad order, which the knob picker follows).",
                details: "Example:\n  cutpad profile move figma 0", minPos: 2, maxPos: 2) { a, c in
            guard let i = Int(a.pos[1]), i >= 0 else { throw UsageError(message: "index must be a number ≥ 0") }
            let r = try c.call("profiles.move", .object([("id", JSON(a.pos[0])), ("index", JSON(i))]))
            c.emit(r, "Order: " + (r["order"]?.array?.map { $0.text }.joined(separator: " ") ?? "?"))
        },

        Command(path: ["key", "set"],
                usage: "key set <profile> <1-6|knob> [--preset ID | --shortcut KEYS | --media NAME | --text T | --open-app APP | --open-url URL | --shell CMD | --run-shortcut NAME | --applescript SRC | --go PROFILE | --tap SPEC | --json KEY_JSON] [--label L] [--toast T] [--hold-name N --hold-left SPEC --hold-right SPEC | --no-hold] [--confirm|--no-confirm] [--double SPEC [--double-toast T] | --no-double] [--bind mic|cam|speaker|clock|none]",
                summary: "Set what a key does. Slots are 1-6 in a 3×2 grid (1 2 3 / 4 5 6), or knob (see `cutpad knob set`).",
                details: """
                    Give at most one action source. Without --label the app suggests a label and toast.
                    Labels are ≤6 chars, toasts ≤10, uppercase ASCII (lowercase is uppercased for you).
                    --hold-* adds a scrub: hold the key and turn the knob. --confirm needs a double tap.
                    --double adds a double-click action: two taps within doubleTapMs (default 300 ms) fire it
                    instead of the tap; a single tap then fires after that window. --double-toast sets its
                    toast (default "<LABEL> X2"). Not with --confirm, which already uses the double tap.
                    --bind makes the label live: mic, cam, speaker (mute state) or clock.

                    \(Keys.validNamesHelp)
                    Media: play_pause next prev stop mute volume_up volume_down brightness_up brightness_down

                    \(ActionSpec.help)

                    Examples:
                      cutpad key set code 3 --shortcut "cmd+shift+p" --label PALETT
                      cutpad key set desktop 1 --open-app Figma
                      cutpad key set desktop 2 --preset media.playpause
                      cutpad key set agent 5 --text "continue" --label CONT
                      cutpad key set desktop 6 --open-url https://calendar.google.com --label CAL
                      cutpad key set desktop 4 --shell "pmset displaysleepnow" --label SLEEP
                      cutpad key set resolve-edit 1 --shortcut "cmd+shift+[" --hold-name EDITS --hold-left up --hold-right down
                      cutpad key set meet 6 --preset meet.leave --confirm
                      cutpad key set code 5 --shortcut cmd+z --label UNDO --double cmd+shift+z --double-toast REDO
                      cutpad key set code 5 --no-double
                    """,
                values: ["preset", "shortcut", "keys", "media", "text", "open-app", "open-url", "shell", "run-shortcut",
                         "applescript", "go", "tap", "key-json", "label", "toast", "hold-name", "hold-left", "hold-right", "bind",
                         "left", "right", "fast-left", "fast-right", "press", "double", "double-toast", "double-press"],
                flags: ["no-hold", "confirm", "no-confirm", "no-fast", "no-double", "no-double-press"],
                acceptsJSONValue: true, minPos: 2, maxPos: 2) { a, c in
            let slot = try Slot.parse(a.pos[1])
            if slot == "knob" { try runKnobSet(a, c, profile: a.pos[0]); return }
            var e = KeyEdit(profile: a.pos[0], slot: slot)
            e.preset = a.value("preset")
            var taps: [JSON] = []
            if let s = a.value("shortcut") ?? a.value("keys") { taps.append(ActionSpec.keys(try Keys.parseShortcut(s))) }
            if let s = a.value("media") { taps.append(ActionSpec.media(try Media.parse(s))) }
            if let s = a.value("text") { taps.append(ActionSpec.text(s)) }
            if let s = a.value("open-app") { taps.append(ActionSpec.host("open_app", try c.ops.resolveApp(s))) }
            if let s = a.value("open-url") { taps.append(ActionSpec.host("open_url", s)) }
            if let s = a.value("shell") { taps.append(ActionSpec.host("shell", s)) }
            if let s = a.value("run-shortcut") { taps.append(ActionSpec.host("shortcut", s)) }
            if let s = a.value("applescript") { taps.append(ActionSpec.host("applescript", s)) }
            if let s = a.value("go") { taps.append(.object([("type", "profile"), ("to", JSON(s))])) }
            if let s = a.value("tap") { taps.append(try c.ops.parseAction(s)) }
            if let s = a.value("json-value") ?? a.value("key-json") {
                do { e.keyJSON = try JSON.parse(s) } catch { throw UsageError(message: "bad key JSON: \(error)") }
            }
            let nSources = taps.count + (e.preset == nil ? 0 : 1) + (e.keyJSON == nil ? 0 : 1)
            if nSources > 1 { throw UsageError(message: "give only one action source (preset, shortcut, media, text, open-app, open-url, shell, …)") }
            e.tap = taps.first
            e.label = a.value("label"); e.toast = a.value("toast")
            if a.has("no-hold") { e.hold = .remove }
            else if a.value("hold-name") != nil || a.value("hold-left") != nil || a.value("hold-right") != nil {
                e.hold = .set(name: a.value("hold-name"), left: try a.value("hold-left").map { try c.ops.parseAction($0) },
                              right: try a.value("hold-right").map { try c.ops.parseAction($0) })
            }
            if a.has("confirm") { e.confirm = true }
            if a.has("no-confirm") { e.confirm = false }
            if a.has("no-double") { e.double = .some(nil) }
            if let s = a.value("double") {
                if a.has("no-double") { throw UsageError(message: "give --double or --no-double, not both") }
                e.double = .some(Ops.doubleAction(try c.ops.parseAction(s)))
            }
            e.doubleToast = a.value("double-toast")
            if let b = a.value("bind") {
                guard ["mic", "cam", "speaker", "clock", "none"].contains(b) else { throw UsageError(message: "--bind must be mic, cam, speaker, clock or none") }
                e.bind = .some(b == "none" ? nil : b)
            }
            if ["left", "right", "fast-left", "fast-right", "press", "double-press"].contains(where: { a.value($0) != nil })
                || a.has("no-fast") || a.has("no-double-press") {
                throw UsageError(message: "--left/--right/--press/--double-press are knob options: use slot 'knob'")
            }
            let r = try c.ops.setKey(e)
            c.emit(r, Render.key(r, slot: a.pos[1]))
        },

        Command(path: ["knob", "set"],
                usage: "knob set <profile> [--preset knob.ID | --json KNOB_JSON] [--label L] [--left SPEC] [--right SPEC] [--fast-left SPEC] [--fast-right SPEC] [--no-fast] [--press SPEC] [--double-press SPEC | --no-double-press]",
                summary: "Set the knob: turn left/right (and fast spin), press, double-press, and its ≤7-char label.",
                details: """
                    Knob presets: cutpad presets --kind knob (knob.volume, knob.scroll, knob.tabs, knob.zoom, …).
                    --double-press fires on two presses within doubleTapMs (default 300 ms); a single press
                    then fires after that window. Hold the knob + turn still picks a profile.

                    \(ActionSpec.help)

                    Examples:
                      cutpad knob set desktop --preset knob.volume
                      cutpad knob set figma --label ZOOM --left "cmd+-" --right "cmd+=" --press "shift+1"
                      cutpad knob set browser --left "media:volume_down" --right "media:volume_up" --label VOL
                      cutpad knob set desktop --press media:play_pause --double-press media:next
                    """,
                values: ["preset", "key-json", "label", "left", "right", "fast-left", "fast-right", "press", "double-press",
                         "double", "double-toast"],
                flags: ["no-fast", "no-double-press", "no-double"], acceptsJSONValue: true, minPos: 1, maxPos: 1) { a, c in
            try runKnobSet(a, c, profile: a.pos[0])
        },

        Command(path: ["key", "show"], usage: "key show <profile> <1-6|knob>", summary: "Show one key or the knob.",
                details: "Example:\n  cutpad key show desktop 3", minPos: 2, maxPos: 2) { a, c in
            let r = try c.ops.getSlot(a.pos[0], try Slot.parse(a.pos[1]))
            c.emit(r, Render.key(r, slot: a.pos[1]))
        },

        Command(path: ["key", "clear"], usage: "key clear <profile> <1-6|knob>", summary: "Make a key (or the knob) do nothing.",
                details: "Example:\n  cutpad key clear desktop 6", minPos: 2, maxPos: 2) { a, c in
            let r = try c.call("slots.clear", .object([("profile", JSON(a.pos[0])), ("slot", try Slot.parse(a.pos[1]))]))
            c.emit(r, "Cleared \(a.pos[0]) slot \(a.pos[1]).")
        },

        Command(path: ["key", "swap"], usage: "key swap <profile> <a> <b>", summary: "Swap two keys (1-6) in a profile.",
                details: "Example:\n  cutpad key swap desktop 1 4", minPos: 3, maxPos: 3) { a, c in
            let x = try Slot.parse(a.pos[1]), y = try Slot.parse(a.pos[2])
            if x == "knob" || y == "knob" { throw UsageError(message: "only keys 1-6 can be swapped") }
            let r = try c.call("slots.swap", .object([("profile", JSON(a.pos[0])), ("a", x), ("b", y)]))
            c.emit(r, "Swapped keys \(a.pos[1]) and \(a.pos[2]) in \(a.pos[0]).")
        },

        Command(path: ["presets"], usage: "presets [--kind key|knob|template] [--category C] [--limit N] [search terms…]",
                summary: "Search the action library (the same presets as the app's library).",
                details: "Use a preset's ID with `key set --preset`, `knob set --preset` or `profile create --template`.\n"
                    + "Dynamic presets: app:<bundleID> (open an app) and profile:<id> (go to a profile).\n\n"
                    + "Examples:\n  cutpad presets screenshot\n  cutpad presets --kind knob\n  cutpad presets --category Meetings",
                values: ["kind", "category", "limit"], maxPos: -1) { a, c in
            var p: [(String, JSON)] = []
            if let k = a.value("kind") {
                guard ["key", "knob", "template"].contains(k) else { throw UsageError(message: "--kind must be key, knob or template") }
                p.append(("kind", JSON(k)))
            }
            if let cat = a.value("category") { p.append(("category", JSON(cat))) }
            if !a.pos.isEmpty { p.append(("query", JSON(a.pos.joined(separator: " ")))) }
            if let l = a.value("limit") { guard let n = Int(l) else { throw UsageError(message: "--limit must be a number") }; p.append(("limit", JSON(n))) }
            let r = try c.call("presets.list", .object(p))
            let rows = (r.array ?? []).map { [$0["id"]?.text ?? "", $0["kind"]?.text ?? "", $0["category"]?.text ?? "",
                                               $0["label"]?.text ?? "", $0["title"]?.text ?? "", $0["subtitle"]?.text ?? ""] }
            c.emit(r, rows.isEmpty ? "No presets match." : Render.table(["ID", "KIND", "CATEGORY", "LABEL", "TITLE", "DESCRIPTION"], rows, maxWidths: [0, 0, 0, 0, 32, 50]))
        },

        Command(path: ["apps"], usage: "apps [query] [--limit N]", summary: "List installed apps with their bundle IDs.",
                details: "Example:\n  cutpad apps figma", values: ["limit"], maxPos: -1) { a, c in
            var p: [(String, JSON)] = []
            if !a.pos.isEmpty { p.append(("query", JSON(a.pos.joined(separator: " ")))) }
            if let l = a.value("limit"), let n = Int(l) { p.append(("limit", JSON(n))) }
            let r = try c.call("apps.list", .object(p))
            let rows = (r.array ?? []).map { [$0["name"]?.text ?? "", $0["bundleID"]?.text ?? "", $0["path"]?.text ?? ""] }
            c.emit(r, rows.isEmpty ? "No apps match." : Render.table(["NAME", "BUNDLE ID", "PATH"], rows))
        },

        Command(path: ["validate"], usage: "validate [file.cutpad|file.json]",
                summary: "Check the current profiles (or a profiles file) for errors and warnings. Exits 1 on errors.",
                details: "Examples:\n  cutpad validate\n  cutpad validate backup.cutpad", maxPos: 1) { a, c in
            var p: JSON = .object([])
            if let f = a.pos.first { p["doc"] = try Ops.readInput(f) }
            let r = try c.call("validate", p)
            c.emit(r, Render.problems(r))
            if !(r["errors"]?.array ?? []).isEmpty { throw ExitCode(1) }
        },

        Command(path: ["sync"], usage: "sync [--no-wait]", summary: "Apply edits to the pad now (the app's Apply to Pad; not automatic by default).",
                details: "Example:\n  cutpad sync", flags: ["no-wait"]) { a, c in
            let r = try c.call("sync", .object([("wait", JSON(!a.has("no-wait")))]))
            let d = r["detail"]?.text ?? ""
            c.emit(r, "Sync: \(r["state"]?.text ?? "?")\(d.isEmpty ? "" : " – \(d)")")
        },

        Command(path: ["show"], usage: "show <profile>", summary: "Switch the pad to a profile right now.",
                details: "To print a profile instead, use `cutpad profile show <id>`.\n\nExample:\n  cutpad show launch", minPos: 1, maxPos: 1) { a, c in
            let r = try c.call("pad.show", .object([("profile", JSON(a.pos[0]))]))
            c.emit(r, "Pad switched to \(a.pos[0]).")
        },

        Command(path: ["drive"], usage: "drive", summary: "Show the pad's CIRCUITPY drive (for firmware updates) until it is unplugged.",
                details: "The pad normally hides its drive and gets profiles over USB serial. This restarts it with the drive mounted;\nunplug or reset the pad to hide it again. Holding the knob down while plugging in does the same.\n\nExample:\n  cutpad drive", minPos: 0, maxPos: 0) { _, c in
            let r = try c.call("pad.drive", .object([]))
            c.emit(r, "The pad restarts with its CIRCUITPY drive shown. Unplug or reset it to hide the drive again.")
        },

        Command(path: ["settings"], usage: "settings [get] | settings set key=value…",
                summary: "Show or change global settings (brightness, knob timing, knob picker, fallback profile, meetings, screen sleep and screensaver).",
                details: """
                    Settings:
                      brightness       LED brightness 0-1
                      fastSpinMs       knob detents closer than this count as a fast spin
                      knobTapMs        knob press shorter than this is a tap
                      doubleTapMs      double-click window in ms, first release to second press (150-800, default 300)
                      fallbackProfile  profile used when no app matches
                      autoMeeting      pin the meeting profile during calls (true/false)
                      meetingUrls      {"host": "profile"} for browser meetings
                      meetingDefault   profile for meetings with no URL match
                      pickerMode       knob hold+turn picker: smart (profiles that fit the frontmost app,
                                       per each profile's picker setting; default) or all (every enabled profile)
                      bootAnimation    play the boot animation at power-up (true/false)
                      screenDimSec     idle seconds before the OLED dims (0 = never, max 3600)
                      screenSleepSec   idle seconds before the screen sleeps (0 = never, max 7200)
                      screenSaver      what shows while asleep: snake, bounce, stars, life, matrix,
                                       pong, lines, fireworks, about (maker + device facts), cycle (rotate) or off
                      macSleepScreen   what shows while the Mac sleeps or is locked (same names; default about)
                      screenOffSec     idle seconds before the saver stops and the panel turns off (0 = never, max 86400)
                      ledSleep         LED off while the screen sleeps (true/false)

                    Values are parsed as JSON when possible, else taken as strings; true/false also
                    accept yes/no and on/off. Keep dim <= sleep <= off.

                    Examples:
                      cutpad settings
                      cutpad settings set brightness=0.3 autoMeeting=false
                      cutpad settings set screenSleepSec=300 screenSaver=stars
                      cutpad settings set screenDimSec=0 screenSleepSec=0 bootAnimation=false
                      cutpad settings set doubleTapMs=250
                      cutpad settings set macSleepScreen=snake
                      cutpad settings set pickerMode=all
                      cutpad settings set 'meetingUrls={"meet.google.com":"meet","teams.microsoft.com":"meet"}'
                    """, maxPos: -1) { a, c in
            let sub = a.pos.first ?? "get"
            switch sub {
            case "get":
                let r = try c.call("settings.get")
                let rows = (r.object ?? []).map { [$0.0, $0.1.object != nil ? $0.1.serialized() : $0.1.text] }
                c.emit(r, Render.table(["SETTING", "VALUE"], rows))
            case "set":
                let pairs = a.pos.dropFirst()
                guard !pairs.isEmpty else { throw UsageError(message: "usage: cutpad settings set key=value…") }
                var s: JSON = .object([])
                for kv in pairs {
                    let (k, v) = try Settings.parsePair(kv)
                    s[k] = v
                }
                let r = try c.call("settings.set", .object([("settings", s)]))
                let rows = (r.object ?? []).map { [$0.0, $0.1.object != nil ? $0.1.serialized() : $0.1.text] }
                c.emit(r, "Saved.\n" + Render.table(["SETTING", "VALUE"], rows))
            default:
                throw UsageError(message: "usage: cutpad settings [get] | settings set key=value…")
            }
        },

        Command(path: ["export"], usage: "export [ids…] [-o file]", summary: "Write profiles (all, or the given ids) as a .cutpad JSON document.",
                details: "Examples:\n  cutpad export > all.cutpad\n  cutpad export figma code -o mine.cutpad", values: ["o", "output"], maxPos: -1) { a, c in
            var p: JSON = .object([])
            if !a.pos.isEmpty { p["ids"] = .array(a.pos.map { JSON.string($0) }) }
            let r = try c.call("export", p)
            let text = r.serialized(pretty: true) + "\n"
            if let f = a.value("o") ?? a.value("output") {
                try text.write(toFile: (f as NSString).expandingTildeInPath, atomically: true, encoding: .utf8)
                let n = r["profiles"]?.array?.count ?? 0
                if c.json { c.out(JSON.object([("file", JSON(f)), ("profiles", JSON(n))]).serialized(pretty: true)) }
                else { c.err("Exported \(n) profile(s) to \(f).") }
            } else {
                Out.write(text)
            }
        },

        Command(path: ["import"], usage: "import <file.cutpad|-> [--replace]",
                summary: "Import profiles. Clashing ids get renamed unless --replace overwrites them.",
                details: "Example:\n  cutpad import mine.cutpad", flags: ["replace"], minPos: 1, maxPos: 1) { a, c in
            let doc = try Ops.readInput(a.pos[0])
            let r = try c.call("import", .object([("doc", doc), ("replace", JSON(a.has("replace")))]))
            c.emit(r, "Imported: " + (r["ids"]?.array?.map { $0.text }.joined(separator: ", ") ?? "nothing"))
        },

        Command(path: ["undo"], usage: "undo", summary: "Undo the last change (made by the API or in the app).",
                details: "Example:\n  cutpad undo") { _, c in
            let r = try c.call("undo")
            c.emit(r, r["undone"]?.bool == true ? "Undone." : "Nothing to undo.")
        },

        Command(path: ["raw"], usage: "raw <method> ['<params json>']", summary: "Call any control-API method (spec §9) and print the JSON result.",
                details: "Example:\n  cutpad raw slots.get '{\"profile\":\"desktop\",\"slot\":1}'", minPos: 1, maxPos: 2) { a, c in
            var params: JSON? = nil
            if a.pos.count > 1 {
                do { params = try JSON.parse(a.pos[1]) } catch { throw UsageError(message: "bad params JSON: \(error)") }
            }
            let r = try c.call(a.pos[0], params)
            c.out(r.serialized(pretty: true))
        },

        Command(path: ["mcp"], usage: "mcp", summary: "Run an MCP server on stdio (for Claude Code and other agents).",
                details: "Setup for Claude Code:\n  claude mcp add cutpad -- cutpad mcp") { _, _ in
            MCPServer().run()
        },

        Command(path: ["version"], usage: "version", summary: "Print the CLI version.") { _, c in
            c.emit(.object([("version", JSON(cliVersion))]), "cutpad \(cliVersion)")
        },
    ]

    static func warnings(_ r: JSON) -> String {
        let w = (r["warnings"]?.array ?? []).map { $0.string ?? $0.serialized() }
        return w.isEmpty ? "" : "\nWarnings:\n" + w.map { "  ! \($0)" }.joined(separator: "\n")
    }

    static func runKnobSet(_ a: Args, _ c: Context, profile: String) throws {
        var e = KnobEdit(profile: profile)
        e.preset = a.value("preset")
        if let s = a.value("json-value") ?? a.value("key-json") {
            do { e.knobJSON = try JSON.parse(s) } catch { throw UsageError(message: "bad knob JSON: \(error)") }
        }
        e.label = a.value("label")
        e.left = try a.value("left").map { try c.ops.parseAction($0) }
        e.right = try a.value("right").map { try c.ops.parseAction($0) }
        if a.has("no-fast") { e.fastLeft = .some(nil); e.fastRight = .some(nil) }
        if let s = a.value("fast-left") { e.fastLeft = .some(try c.ops.parseAction(s)) }
        if let s = a.value("fast-right") { e.fastRight = .some(try c.ops.parseAction(s)) }
        e.press = try a.value("press").map { try c.ops.parseAction($0) }
        if a.has("no-double-press") { e.doublePress = .some(nil) }
        if let s = a.value("double-press") {
            if a.has("no-double-press") { throw UsageError(message: "give --double-press or --no-double-press, not both") }
            e.doublePress = .some(Ops.doubleAction(try c.ops.parseAction(s)))
        }
        if a.value("double") != nil || a.has("no-double") || a.value("double-toast") != nil {
            throw UsageError(message: "for the knob use --double-press SPEC / --no-double-press (the knob has no toast)")
        }
        if a.value("toast") != nil || a.value("hold-name") != nil || a.has("confirm") || a.value("bind") != nil {
            throw UsageError(message: "the knob has no toast, hold, confirm or bind; use --label, --left, --right, --press, --double-press")
        }
        if let tap = a.value("shortcut") ?? a.value("tap") ?? a.value("media") {
            _ = tap
            throw UsageError(message: "for the knob use --press (tap), --left/--right (turn) or --preset knob.ID")
        }
        let r = try c.ops.setKnob(e)
        c.emit(r, Render.key(r, slot: "knob"))
    }

    // MARK: Help

    static let groups: [(String, [String])] = [
        ("Look", ["status", "profiles", "profile show", "key show", "presets", "apps", "validate"]),
        ("Profiles", ["profile create", "profile set", "profile put", "profile rename", "profile move", "profile delete"]),
        ("Keys and knob", ["key set", "knob set", "key clear", "key swap"]),
        ("Pad", ["show", "sync", "settings", "drive"]),
        ("Files and history", ["export", "import", "undo"]),
        ("Other", ["raw", "mcp", "version"]),
    ]

    static func mainHelp() -> String {
        var s = """
            cutpad: configure CutPad (6-key + knob macropad) from the shell or an AI agent.
            Talks to CutPad.app over its control socket and launches the app if needed.

            usage: cutpad <command> [args] [--json] [--help]

            """
        for (g, names) in groups {
            s += "\n\(g):\n"
            for n in names {
                guard let c = all.first(where: { $0.name == n }) else { continue }
                s += "  " + Render.pad(n, 16) + c.summary.components(separatedBy: ". ").first!.trimmingCharacters(in: CharacterSet(charactersIn: ".")) + "\n"
            }
        }
        s += """

            Slots: keys 1-6 in a 3×2 grid (1 2 3 / 4 5 6) plus the knob. Labels ≤6, toasts ≤10, uppercase ASCII.
            Typical flow: status → profiles → profile show <id> → key set … → validate → sync (applies the edits to the pad).

            Examples:
              cutpad profile show desktop
              cutpad key set desktop 3 --open-app Figma
              cutpad knob set desktop --preset knob.volume
              cutpad profile create MEETING --template template.meeting
              claude mcp add cutpad -- cutpad mcp

            Exit codes: 0 ok, 1 error, 2 usage. Env: CUTPAD_CONTROL_SOCKET (socket path), CUTPAD_NO_LAUNCH=1.
            Run `cutpad <command> --help` for details.
            """
        return s
    }

    static func groupHelp(_ g: String) -> String {
        let subs = all.filter { $0.path.first == g }
        return "usage:\n" + subs.map { "  cutpad \($0.usage)\n      \($0.summary)" }.joined(separator: "\n")
            + "\n\nRun `cutpad \(g) <subcommand> --help` for details."
    }
}

struct ExitCode: Error { let code: Int32; init(_ c: Int32) { code = c } }
