// `cutpad mcp`: a Model Context Protocol server on stdio (newline-delimited JSON-RPC 2.0).
// Each tool maps onto the app's control API (§9); failures come back as tool results with
// isError, so the agent sees the app's message.
import Foundation

final class MCPServer {
    static let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    private lazy var ops = Ops(client: ControlClient())
    private var tools: [Tool] = []

    struct Tool {
        let name: String
        let title: String
        let description: String
        let schema: JSON
        var readOnly = false
        var destructive = false
        let run: (JSON) throws -> (String, JSON)
    }

    init() { tools = makeTools() }

    /// Tools that can put a shell / AppleScript action on a key. They are flagged destructive
    /// so MCP clients ask before running them instead of auto-approving.
    static let canWriteScripts: Set<String> = ["cutpad_create_profile", "cutpad_update_profile", "cutpad_set_key",
                                               "cutpad_set_knob", "cutpad_import"]

    // MARK: Loop

    func run() {
        while let line = readLine(strippingNewline: true) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty { continue }
            let msg: JSON
            do { msg = try JSON.parse(t) } catch {
                send(.object([("jsonrpc", "2.0"), ("id", .null),
                              ("error", .object([("code", JSON(-32700)), ("message", JSON("parse error: \(error)"))]))]))
                continue
            }
            if let batch = msg.array {   // older protocol versions allowed batches
                let replies = batch.compactMap(handle)
                if !replies.isEmpty { send(.array(replies)) }
            } else if let r = handle(msg) {
                send(r)
            }
        }
    }

    private func send(_ j: JSON) {
        Out.write(j.serialized() + "\n")
    }

    private func log(_ s: String) {
        Out.write("cutpad mcp: " + s + "\n", fd: STDERR_FILENO)
    }

    /// Returns the response for a request, nil for notifications and responses.
    private func handle(_ msg: JSON) -> JSON? {
        guard let method = msg["method"]?.string else { return nil } // a response to us, or junk
        let id = msg["id"]
        let params = msg["params"] ?? .object([])
        guard let rid = id, !rid.isNull else { return nil }         // notification
        func ok(_ r: JSON) -> JSON { .object([("jsonrpc", "2.0"), ("id", rid), ("result", r)]) }
        func err(_ c: Int, _ m: String) -> JSON {
            .object([("jsonrpc", "2.0"), ("id", rid), ("error", .object([("code", JSON(c)), ("message", JSON(m))]))])
        }
        switch method {
        case "initialize":
            let asked = params["protocolVersion"]?.string ?? MCPServer.supportedVersions[0]
            let version = MCPServer.supportedVersions.contains(asked) ? asked : MCPServer.supportedVersions[0]
            return ok(.object([
                ("protocolVersion", JSON(version)),
                ("capabilities", .object([("tools", .object([("listChanged", false)])),
                                          ("resources", .object([("listChanged", false)]))])),
                ("serverInfo", .object([("name", "cutpad"), ("title", "CutPad"), ("version", JSON(cliVersion))])),
                ("instructions", JSON(MCPServer.instructions)),
            ]))
        case "ping":
            return ok(.object([]))
        case "tools/list":
            return ok(.object([("tools", .array(tools.map { t in
                .object([("name", JSON(t.name)), ("title", JSON(t.title)), ("description", JSON(t.description)),
                         ("inputSchema", t.schema),
                         ("annotations", .object([("title", JSON(t.title)), ("readOnlyHint", JSON(t.readOnly)),
                                                  ("destructiveHint", JSON(t.destructive || MCPServer.canWriteScripts.contains(t.name))), ("openWorldHint", false)]))])
            }))]))
        case "tools/call":
            guard let name = params["name"]?.string else { return err(-32602, "missing tool name") }
            guard let tool = tools.first(where: { $0.name == name }) else { return err(-32602, "unknown tool: \(name)") }
            let args = params["arguments"].flatMap { $0.isNull ? nil : $0 } ?? .object([])
            return ok(callTool(tool, args))
        case "resources/list":
            return ok(.object([("resources", .array([.object([
                ("uri", JSON(MCPServer.guideURI)), ("name", "cutpad-guide"), ("title", "CutPad profile schema and guide"),
                ("description", "Concepts, the profile/key/knob/action JSON schema and key names."),
                ("mimeType", "text/markdown"),
            ])]))]))
        case "resources/templates/list":
            return ok(.object([("resourceTemplates", .array([]))]))
        case "resources/read":
            guard params["uri"]?.string == MCPServer.guideURI else { return err(-32002, "resource not found") }
            return ok(.object([("contents", .array([.object([
                ("uri", JSON(MCPServer.guideURI)), ("mimeType", "text/markdown"), ("text", JSON(MCPServer.guide)),
            ])]))]))
        case "prompts/list":
            return ok(.object([("prompts", .array([]))]))
        default:
            return err(-32601, "method not found: \(method)")
        }
    }

    private func callTool(_ t: Tool, _ args: JSON) -> JSON {
        func errorResult(_ text: String, _ e: JSON) -> JSON {
            .object([("content", .array([.object([("type", "text"), ("text", JSON(text))])])),
                     ("structuredContent", .object([("error", e)])), ("isError", true)])
        }
        do {
            guard args.object != nil else { throw UsageError(message: "arguments must be an object") }
            let (text, data) = try t.run(args)
            let structured: JSON = data.object != nil ? data : .object([("result", data)])
            let body = text.isEmpty ? data.serialized() : text + "\n\n" + data.serialized()
            return .object([("content", .array([.object([("type", "text"), ("text", JSON(body))])])),
                            ("structuredContent", structured), ("isError", false)])
        } catch let e as ControlError {
            return errorResult(e.fullMessage, e.json)
        } catch let e as UsageError {
            return errorResult(e.message, .object([("code", JSON(ControlError.badParams)), ("message", JSON(e.message))]))
        } catch {
            return errorResult("\(error)", .object([("code", JSON(1)), ("message", JSON("\(error)"))]))
        }
    }

    // MARK: Argument helpers

    private func str(_ a: JSON, _ k: String, required: Bool = false) throws -> String? {
        guard let v = a[k], !v.isNull else {
            if required { throw UsageError(message: "missing required argument '\(k)'") }
            return nil
        }
        if let s = v.string { return s }
        if let n = v.int { return String(n) }
        throw UsageError(message: "'\(k)' must be a string")
    }
    private func req(_ a: JSON, _ k: String) throws -> String { try str(a, k, required: true)! }
    private func flag(_ a: JSON, _ k: String) throws -> Bool? {
        guard let v = a[k], !v.isNull else { return nil }
        if let b = v.bool { return b }
        switch v.text.lowercased() {
        case "true": return true
        case "false": return false
        default: throw UsageError(message: "'\(k)' must be true or false")
        }
    }
    private func obj(_ a: JSON, _ k: String) throws -> JSON? {
        guard let v = a[k], !v.isNull else { return nil }
        if v.object != nil { return v }
        if let s = v.string, let p = try? JSON.parse(s), p.object != nil { return p } // tolerate JSON-in-a-string
        throw UsageError(message: "'\(k)' must be an object")
    }
    private func action(_ a: JSON, _ k: String) throws -> JSON? {
        guard let v = a[k], !v.isNull else { return nil }
        if v.object != nil { return v }
        guard let s = v.string else { throw UsageError(message: "'\(k)' must be an action spec string or Action object") }
        return try ops.parseAction(s)
    }

    // MARK: Schemas

    private static func schema(_ props: [(String, JSON)], required: [String] = []) -> JSON {
        var s: JSON = .object([("type", "object"), ("properties", .object(props)), ("additionalProperties", false)])
        if !required.isEmpty { s["required"] = .array(required.map { JSON.string($0) }) }
        return s
    }
    private static func s(_ d: String) -> JSON { .object([("type", "string"), ("description", JSON(d))]) }
    private static func e(_ d: String, _ vals: [String]) -> JSON {
        .object([("type", "string"), ("enum", .array(vals.map { JSON.string($0) })), ("description", JSON(d))])
    }
    private static func i(_ d: String, min: Int? = nil, max: Int? = nil) -> JSON {
        var o: JSON = .object([("type", "integer"), ("description", JSON(d))])
        if let m = min { o["minimum"] = JSON(m) }
        if let m = max { o["maximum"] = JSON(m) }
        return o
    }
    private static func b(_ d: String) -> JSON { .object([("type", "boolean"), ("description", JSON(d))]) }
    private static func o(_ d: String) -> JSON { .object([("type", "object"), ("description", JSON(d))]) }
    private static func arr(_ d: String) -> JSON {
        .object([("type", "array"), ("items", .object([("type", "string")])), ("description", JSON(d))])
    }

    static let actionDoc = "Action spec string: a shortcut like \"cmd+shift+4\" (or \"keys:cmd+z\"), \"media:volume_up\", "
        + "\"text:hello\", \"open:<bundleID|App Name>\", \"url:https://…\", \"shell:<cmd>\", \"shortcut:<Shortcuts.app name>\", "
        + "\"host:mic_toggle\", \"profile:next|prev|<id>\", \"shuttle:1\", \"none\". An Action JSON object (spec §2) is also accepted."

    // MARK: Tools

    private func makeTools() -> [Tool] {
        let S = MCPServer.self
        let profileArg = S.s("Profile id, e.g. \"desktop\" (see cutpad_list_profiles).")
        return [
            Tool(name: "cutpad_status", title: "CutPad status",
                 description: "App version, whether the pad is connected, the profile it shows, sync state, meeting state. Call first.",
                 schema: S.schema([]), readOnly: true) { _ in
                let r = try self.ops.call("status")
                return (Render.status(r), r)
            },
            Tool(name: "cutpad_list_profiles", title: "List profiles",
                 description: "All profiles in pad order: id, name, apps (bundle-ID prefixes that auto-select it; empty = manual only), color, enabled (false = kept on the Mac only, not on the pad), picker (auto|always|app|never: when it shows in the knob hold+turn picker), onPad (the pad's copy matches).",
                 schema: S.schema([]), readOnly: true) { _ in
                let r = try self.ops.call("profiles.list")
                // Fill in the omitted-when-default fields so agents always see them.
                let full: JSON = .array((r.array ?? []).map { p in
                    var p = p
                    p["enabled"] = JSON(ProfileFlags.enabled(p))
                    p["picker"] = JSON(ProfileFlags.picker(p))
                    return p
                })
                return (Render.profilesTable(r), .object([("profiles", full)]))
            },
            Tool(name: "cutpad_get_profile", title: "Get profile",
                 description: "Full profile JSON (spec §2: id, name, apps, color, enabled, picker, onEnter, knob{label,turn{left,right,fastLeft,fastRight},press,doublePress}, keys[6]{label,toast,tap,hold,confirm,bind,double,doubleToast}) plus a text grid of the pad. Keys are slots 1-6, row-major 1 2 3 / 4 5 6.",
                 schema: S.schema([("id", profileArg)], required: ["id"]), readOnly: true) { a in
                var r = try self.ops.call("profiles.get", .object([("id", JSON(try self.req(a, "id")))]))
                return (Render.profile(r), { r["enabled"] = JSON(ProfileFlags.enabled(r)); r["picker"] = JSON(ProfileFlags.picker(r)); return r }())
            },
            Tool(name: "cutpad_create_profile", title: "Create profile",
                 description: "Create a profile. Name ≤10 chars (OLED header). apps: bundle IDs or installed app names that auto-select it. Start from a template (cutpad_search_presets kind=template, e.g. template.meeting) or copy an existing profile. enabled=false keeps it on the Mac only (not on the pad); picker sets when it shows in the knob picker. Returns the new id. Run cutpad_sync to apply.",
                 schema: S.schema([("name", S.s("Display name, ≤10 chars, e.g. \"FIGMA\".")),
                                   ("apps", S.arr("Bundle IDs (e.g. com.figma.Desktop) or app names; [] or omitted = manual only.")),
                                   ("template", S.s("Template id, e.g. template.generic-app, template.meeting, template.coding.")),
                                   ("copy_from", S.s("Profile id to copy keys and knob from.")),
                                   ("id", S.s("Explicit id ([a-z0-9-], ≤24 chars). Derived from name if omitted.")),
                                   ("enabled", S.b("false = keep it on the Mac only, not sent to the pad. Default true.")),
                                   ("picker", S.e(MCPServer.pickerDoc, ProfileFlags.pickers))],
                                  required: ["name"])) { a in
                var p: [(String, JSON)] = [("name", JSON(try self.req(a, "name").uppercased()))]
                if let apps = a["apps"]?.array {
                    p.append(("apps", .array(try apps.map { JSON(try self.ops.resolveApp($0.string ?? "")) })))
                }
                if let t = try self.str(a, "template") { p.append(("template", JSON(t))) }
                if let c = try self.str(a, "copy_from") { p.append(("copyFrom", JSON(c))) }
                if let i = try self.str(a, "id") { p.append(("id", JSON(i))) }
                let enabled = try self.flag(a, "enabled")
                let picker = try self.str(a, "picker").map { try ProfileFlags.picker($0) }
                if let e = enabled { p.append(("enabled", JSON(e))) }
                if let pk = picker { p.append(("picker", JSON(pk))) }
                let r = try self.ops.call("profiles.create", .object(p))
                let id = r["id"]?.string ?? "?"
                try Ops.ensureCreateFlags(self.ops, id: id, enabled: enabled, picker: picker)
                return ("Created profile \(id)." + (enabled == false ? " Disabled: not on the pad until enabled." : ""), r)
            },
            Tool(name: "cutpad_update_profile", title: "Update profile",
                 description: "Either turn a profile on/off for the pad and set its knob-picker mode (give id plus enabled and/or picker), or create/replace a whole profile from full Profile JSON (give profile; spec §2; matched by profile.id; exactly 6 keys; enabled/picker override its fields). Disabled profiles stay on the Mac but are not sent to the pad; the fallback profile must stay enabled. Validated; returns warnings. Prefer cutpad_set_key/cutpad_set_knob for single slots. Run cutpad_sync after edits to apply them to the pad.",
                 schema: S.schema([("id", S.s("Profile id to change enabled/picker on (when not sending a whole profile).")),
                                   ("enabled", S.b("true = on the pad; false = kept on the Mac only, not sent to the pad.")),
                                   ("picker", S.e(MCPServer.pickerDoc, ProfileFlags.pickers)),
                                   ("profile", S.o("Complete Profile JSON object (to replace the whole profile)."))])) { a in
                let enabled = try self.flag(a, "enabled")
                let picker = try self.str(a, "picker").map { try ProfileFlags.picker($0) }
                let r: JSON
                if var prof = try self.obj(a, "profile") {
                    try Ops.applyProfileFlags(&prof, enabled: enabled, picker: picker)
                    r = try self.ops.call("profiles.put", .object([("profile", prof)]))
                } else if let id = try self.str(a, "id") {
                    guard enabled != nil || picker != nil else { throw UsageError(message: "give enabled and/or picker with id, or a whole profile") }
                    r = try self.ops.setProfileFlags(id, enabled: enabled, picker: picker)
                } else {
                    throw UsageError(message: "give a whole 'profile', or 'id' with 'enabled' and/or 'picker'")
                }
                var msg = "Saved \(r["id"]?.text ?? "profile")."
                if let e = enabled { msg += e ? " Enabled." : " Disabled: kept on the Mac, not on the pad." }
                if let pk = picker { msg += " Knob picker: \(pk)." }
                return (msg + " Run cutpad_sync to apply." + Commands.warnings(r), r)
            },
            Tool(name: "cutpad_delete_profile", title: "Delete profile",
                 description: "Delete a profile. Reversible with cutpad_undo.",
                 schema: S.schema([("id", profileArg)], required: ["id"]), destructive: true) { a in
                let id = try self.req(a, "id")
                let r = try self.ops.call("profiles.delete", .object([("id", JSON(id))]))
                return ("Deleted \(id).", r)
            },
            Tool(name: "cutpad_rename_profile", title: "Rename profile",
                 description: "Change a profile's display name (≤10 chars) and/or id; references to the old id are updated.",
                 schema: S.schema([("id", profileArg), ("name", S.s("New display name.")), ("new_id", S.s("New id ([a-z0-9-], ≤24)."))],
                                  required: ["id"])) { a in
                var p: [(String, JSON)] = [("id", JSON(try self.req(a, "id")))]
                if let n = try self.str(a, "name") { p.append(("name", JSON(n.uppercased()))) }
                if let n = try self.str(a, "new_id") { p.append(("newId", JSON(n))) }
                let r = try self.ops.call("profiles.rename", .object(p))
                return ("Profile is now \(r["id"]?.text ?? "?").", r)
            },
            Tool(name: "cutpad_move_profile", title: "Move profile",
                 description: "Move a profile to a 0-based index in the list (the pad order, which the knob picker follows).",
                 schema: S.schema([("id", profileArg), ("index", S.i("0-based target index.", min: 0))], required: ["id", "index"])) { a in
                guard let i = a["index"]?.int else { throw UsageError(message: "'index' must be an integer") }
                let r = try self.ops.call("profiles.move", .object([("id", JSON(try self.req(a, "id"))), ("index", JSON(i))]))
                return ("Order: " + (r["order"]?.array?.map { $0.text }.joined(separator: " ") ?? ""), r)
            },
            Tool(name: "cutpad_set_key", title: "Set key",
                 description: """
                    Set what key 1-6 does (row-major grid: 1 2 3 / 4 5 6). Give exactly one action source: preset, shortcut, media, text, open_app, open_url, shell, action or key_json; or only label/toast/hold/confirm/bind/double/doubleToast to adjust the current key. Without a label the app suggests one. Labels ≤6 chars, toasts ≤10, uppercase ASCII. hold = hold the key and turn the knob to scrub. double = a second action fired by a double click (two taps within settings.doubleTapMs, default 300 ms); a single tap on such a key fires after that window. double and confirm can't be combined. Shortcut key names: cmd opt shift ctrl, a-z, 0-9, f1-f12, enter esc backspace delete tab space, left right up down home end pageup pagedown, - = [ ] \\ ; ' ` , . /. Returns the new Key JSON.
                    """,
                 schema: S.schema([
                    ("profile", profileArg),
                    ("slot", S.i("Key number 1-6.", min: 1, max: 6)),
                    ("preset", S.s("Library preset id (cutpad_search_presets), e.g. media.playpause, shot.area, app:com.figma.Desktop, profile:launch.")),
                    ("shortcut", S.s("Key chord, e.g. \"cmd+shift+4\", \"ctrl+cmd+q\", \"opt+v\", \"f12\", \"space\".")),
                    ("media", S.e("Media key.", ["play_pause", "next", "prev", "stop", "mute", "volume_up", "volume_down", "brightness_up", "brightness_down"])),
                    ("text", S.s("Text the pad types (ASCII, US layout).")),
                    ("open_app", S.s("App to open: bundle ID or installed app name.")),
                    ("open_url", S.s("URL to open.")),
                    ("shell", S.s("Shell command run by the Mac app with /bin/zsh -lc.")),
                    ("action", S.s(MCPServer.actionDoc)),
                    ("key_json", S.o("Full Key JSON {label,toast,tap,hold,confirm,bind,double,doubleToast} (spec §2).")),
                    ("label", S.s("Grid label, ≤6 chars.")),
                    ("toast", S.s("Text shown big when fired, ≤10 chars.")),
                    ("hold", .object([("type", "object"), ("description", JSON("Hold+turn scrub. left/right: " + MCPServer.actionDoc)),
                                      ("properties", .object([("name", S.s("Scrub name shown on the OLED, e.g. TRACKS.")),
                                                              ("left", S.s("Action when turned left.")),
                                                              ("right", S.s("Action when turned right."))]))])),
                    ("remove_hold", S.b("Remove the key's hold scrub.")),
                    ("confirm", S.b("Require a double tap within 1 s (for destructive keys like LEAVE).")),
                    ("double", S.s("Double-click action (action spec, e.g. \"cmd+shift+z\"); \"none\" or null removes it.")),
                    ("doubleToast", S.s("Toast for the double-click action, ≤10 chars (empty = \"<LABEL> X2\").")),
                    ("bind", S.e("Live label source; none clears.", ["mic", "cam", "speaker", "clock", "none"])),
                 ], required: ["profile", "slot"])) { a in
                let slot = try Slot.parse(a["slot"] ?? .null)
                if slot == "knob" { throw UsageError(message: "use cutpad_set_knob for the knob") }
                var e = KeyEdit(profile: try self.req(a, "profile"), slot: slot)
                e.preset = try self.str(a, "preset")
                var taps: [JSON] = []
                if let s = try self.str(a, "shortcut") { taps.append(ActionSpec.keys(try Keys.parseShortcut(s))) }
                if let s = try self.str(a, "media") { taps.append(ActionSpec.media(try Media.parse(s))) }
                if let s = try self.str(a, "text") { taps.append(ActionSpec.text(s)) }
                if let s = try self.str(a, "open_app") { taps.append(ActionSpec.host("open_app", try self.ops.resolveApp(s))) }
                if let s = try self.str(a, "open_url") { taps.append(ActionSpec.host("open_url", s)) }
                if let s = try self.str(a, "shell") { taps.append(ActionSpec.host("shell", s)) }
                if let s = try self.action(a, "action") { taps.append(s) }
                e.keyJSON = try self.obj(a, "key_json")
                if taps.count + (e.preset == nil ? 0 : 1) + (e.keyJSON == nil ? 0 : 1) > 1 {
                    throw UsageError(message: "give only one of preset, shortcut, media, text, open_app, open_url, shell, action, key_json")
                }
                e.tap = taps.first
                e.label = try self.str(a, "label"); e.toast = try self.str(a, "toast")
                if a["remove_hold"]?.bool == true { e.hold = .remove }
                else if let h = try self.obj(a, "hold") {
                    e.hold = .set(name: try self.str(h, "name"), left: try self.action(h, "left"), right: try self.action(h, "right"))
                }
                e.confirm = a["confirm"]?.bool
                if let v = a["double"] {
                    e.double = .some(v.isNull ? nil : Ops.doubleAction(try self.action(a, "double")))
                }
                e.doubleToast = try self.str(a, "doubleToast") ?? self.str(a, "double_toast")
                if let b = try self.str(a, "bind") { e.bind = .some(b == "none" ? nil : b) }
                let r = try self.ops.setKey(e)
                return (Render.key(r, slot: slot.text), r)
            },
            Tool(name: "cutpad_set_knob", title: "Set knob",
                 description: "Set a profile's knob: a knob preset (cutpad_search_presets kind=knob, e.g. knob.volume, knob.scroll, knob.zoom, knob.tabs), full knob_json, or individual parts. Turn actions fire once per detent; fast_left/fast_right fire when spun fast (null = same as normal). doublePress fires on two presses within settings.doubleTapMs (a single press then waits that long). Label ≤7 chars. Action parts: " + MCPServer.actionDoc,
                 schema: S.schema([
                    ("profile", profileArg),
                    ("preset", S.s("Knob preset id, e.g. knob.volume.")),
                    ("knob_json", S.o("Full Knob JSON {label, turn{left,right,fastLeft,fastRight}, press, doublePress}.")),
                    ("label", S.s("Knob label, ≤7 chars, e.g. VOLUME.")),
                    ("left", S.s("Turn left action.")), ("right", S.s("Turn right action.")),
                    ("fast_left", S.s("Fast spin left action, or \"none\" to clear.")), ("fast_right", S.s("Fast spin right action, or \"none\" to clear.")),
                    ("press", S.s("Knob tap action.")),
                    ("doublePress", S.s("Knob double-press action; \"none\" or null removes it.")),
                 ], required: ["profile"])) { a in
                var e = KnobEdit(profile: try self.req(a, "profile"))
                e.preset = try self.str(a, "preset")
                e.knobJSON = try self.obj(a, "knob_json")
                e.label = try self.str(a, "label")
                e.left = try self.action(a, "left"); e.right = try self.action(a, "right")
                func fast(_ k: String) throws -> JSON?? {
                    guard a[k] != nil else { return nil }
                    if a[k]!.isNull || a[k]!.string == "none" { return .some(nil) }
                    return .some(try self.action(a, k))
                }
                e.fastLeft = try fast("fast_left"); e.fastRight = try fast("fast_right")
                e.press = try self.action(a, "press")
                for k in ["doublePress", "double_press"] where a[k] != nil {
                    e.doublePress = .some(a[k]!.isNull ? nil : Ops.doubleAction(try self.action(a, k)))
                }
                let r = try self.ops.setKnob(e)
                return (Render.key(r, slot: "knob"), r)
            },
            Tool(name: "cutpad_clear_key", title: "Clear key",
                 description: "Make a key (1-6) or the knob do nothing.",
                 schema: S.schema([("profile", profileArg), ("slot", S.s("\"1\"-\"6\" or \"knob\" (an integer 1-6 also works)."))],
                                  required: ["profile", "slot"]), destructive: true) { a in
                let slot = try Slot.parse(a["slot"] ?? .null)
                let p = try self.req(a, "profile")
                let r = try self.ops.call("slots.clear", .object([("profile", JSON(p)), ("slot", slot)]))
                return ("Cleared \(p) slot \(slot.text).", r)
            },
            Tool(name: "cutpad_swap_keys", title: "Swap keys",
                 description: "Swap two keys (1-6) within a profile.",
                 schema: S.schema([("profile", profileArg), ("a", S.i("First key 1-6.", min: 1, max: 6)), ("b", S.i("Second key 1-6.", min: 1, max: 6))],
                                  required: ["profile", "a", "b"])) { a in
                let x = try Slot.parse(a["a"] ?? .null), y = try Slot.parse(a["b"] ?? .null)
                if x == "knob" || y == "knob" { throw UsageError(message: "only keys 1-6 can be swapped") }
                let r = try self.ops.call("slots.swap", .object([("profile", JSON(try self.req(a, "profile"))), ("a", x), ("b", y)]))
                return ("Swapped keys \(x.text) and \(y.text).", r)
            },
            Tool(name: "cutpad_search_presets", title: "Search presets",
                 description: "Search the action library: key presets (use with cutpad_set_key preset), knob presets (cutpad_set_knob preset) and profile templates (cutpad_create_profile template). Also dynamic: app:<bundleID>, profile:<id>.",
                 schema: S.schema([("query", S.s("Search words, e.g. \"screenshot\", \"mute\", \"zoom\".")),
                                   ("kind", S.e("Restrict to one kind.", ["key", "knob", "template"])),
                                   ("category", S.s("Category, e.g. Media, System, Screenshots, Apps, Web, Editing, Meetings.")),
                                   ("limit", S.i("Max results (default 40).", min: 1))]), readOnly: true) { a in
                var p: [(String, JSON)] = []
                if let q = try self.str(a, "query") { p.append(("query", JSON(q))) }
                if let k = try self.str(a, "kind") { p.append(("kind", JSON(k))) }
                if let c = try self.str(a, "category") { p.append(("category", JSON(c))) }
                p.append(("limit", JSON(a["limit"]?.int ?? 40)))
                let r = try self.ops.call("presets.list", .object(p))
                let lines = (r.array ?? []).map { "\($0["id"]?.text ?? "") [\($0["kind"]?.text ?? "")] \($0["title"]?.text ?? "") – \($0["subtitle"]?.text ?? "") (label \($0["label"]?.text ?? ""))" }
                return (lines.isEmpty ? "No presets match." : lines.joined(separator: "\n"), .object([("presets", r)]))
            },
            Tool(name: "cutpad_list_apps", title: "List installed apps",
                 description: "Installed apps with bundle IDs, for open_app actions and profile app matching.",
                 schema: S.schema([("query", S.s("Filter by name or bundle ID.")), ("limit", S.i("Max results.", min: 1))]), readOnly: true) { a in
                var p: [(String, JSON)] = []
                if let q = try self.str(a, "query") { p.append(("query", JSON(q))) }
                if let l = a["limit"]?.int { p.append(("limit", JSON(l))) }
                let r = try self.ops.call("apps.list", .object(p))
                let lines = (r.array ?? []).map { "\($0["name"]?.text ?? "") – \($0["bundleID"]?.text ?? "")" }
                return (lines.isEmpty ? "No apps match." : lines.joined(separator: "\n"), .object([("apps", r)]))
            },
            Tool(name: "cutpad_validate", title: "Validate",
                 description: "Check the current profiles (or a given ProfilesDoc) for errors and warnings (label lengths, key names, duplicate ids…).",
                 schema: S.schema([("doc", S.o("Optional ProfilesDoc to validate instead of the current one."))]), readOnly: true) { a in
                var p: JSON = .object([])
                if let d = try self.obj(a, "doc") { p["doc"] = d }
                let r = try self.ops.call("validate", p)
                return (Render.problems(r), r)
            },
            Tool(name: "cutpad_sync", title: "Sync to pad",
                 description: "Apply the edits to the pad now (same as the app's Apply to Pad) and wait for the result. Edits are not sent automatically by default: call this once after a batch of changes.",
                 schema: S.schema([])) { _ in
                let r = try self.ops.call("sync", .object([("wait", true)]))
                return ("Sync: \(r["state"]?.text ?? "?") \(r["detail"]?.text ?? "")", r)
            },
            Tool(name: "cutpad_show_profile", title: "Show profile on pad",
                 description: "Switch the physical pad to a profile right now (does not change any config).",
                 schema: S.schema([("id", profileArg)], required: ["id"])) { a in
                let id = try self.req(a, "id")
                let r = try self.ops.call("pad.show", .object([("profile", JSON(id))]))
                return ("Pad switched to \(id).", r)
            },
            Tool(name: "cutpad_undo", title: "Undo",
                 description: "Undo the last change (from the API or the app's UI).",
                 schema: S.schema([])) { _ in
                let r = try self.ops.call("undo")
                return (r["undone"]?.bool == true ? "Undone." : "Nothing to undo.", r)
            },
            Tool(name: "cutpad_get_settings", title: "Get settings",
                 description: "Global settings: brightness (0-1), fastSpinMs, knobTapMs, doubleTapMs (double-click window, ms), fallbackProfile, autoMeeting, meetingUrls {host: profile}, meetingDefault, pickerMode (smart|all: knob hold+turn picker), and the OLED screen: bootAnimation (bool), screenDimSec, screenSleepSec, screenOffSec (idle seconds, 0 = never), screenSaver (snake|bounce|stars|life|matrix|pong|lines|fireworks|cycle|off), ledSleep (bool).",
                 schema: S.schema([]), readOnly: true) { _ in
                let r = try self.ops.call("settings.get")
                return ("", r)
            },
            Tool(name: "cutpad_set_settings", title: "Change settings",
                 description: "Change global settings; pass only the fields to change. pickerMode smart (knob picker lists profiles that fit the frontmost app, per each profile's picker; default) or all (every enabled profile). doubleTapMs 150-800 (double-click window in ms, default 300). Screen: screenDimSec 0-3600, screenSleepSec 0-7200, screenOffSec 0-86400 (idle seconds, 0 = never; keep dim <= sleep <= off), screenSaver snake|bounce|stars|life|matrix|pong|lines|fireworks|cycle|off, bootAnimation and ledSleep true/false.",
                 schema: S.schema([("settings", S.o("Partial settings object, e.g. {\"brightness\":0.3} or {\"screenSleepSec\":300,\"screenSaver\":\"stars\"}."))], required: ["settings"])) { a in
                guard let s = try self.obj(a, "settings") else { throw UsageError(message: "missing required argument 'settings'") }
                let r = try self.ops.call("settings.set", .object([("settings", try Settings.normalize(s))]))
                return ("Saved.", r)
            },
            Tool(name: "cutpad_export", title: "Export profiles",
                 description: "Export profiles (all, or the given ids) as a ProfilesDoc JSON ({version, settings, profiles}) suitable for cutpad_import or a .cutpad file.",
                 schema: S.schema([("ids", S.arr("Profile ids; omit for all."))]), readOnly: true) { a in
                var p: JSON = .object([])
                if let ids = a["ids"]?.array { p["ids"] = .array(ids) }
                let r = try self.ops.call("export", p)
                return ("Exported \(r["profiles"]?.array?.count ?? 0) profile(s).", r)
            },
            Tool(name: "cutpad_import", title: "Import profiles",
                 description: "Import a ProfilesDoc. Clashing ids are renamed unless replace is true (then they are overwritten).",
                 schema: S.schema([("doc", S.o("ProfilesDoc JSON {version, profiles:[…]}.")), ("replace", S.b("Overwrite profiles with the same id."))],
                                  required: ["doc"])) { a in
                guard let d = try self.obj(a, "doc") else { throw UsageError(message: "missing required argument 'doc'") }
                let r = try self.ops.call("import", .object([("doc", d), ("replace", JSON(a["replace"]?.bool ?? false))]))
                return ("Imported: " + (r["ids"]?.array?.map { $0.text }.joined(separator: ", ") ?? ""), r)
            },
        ]
    }

    // MARK: Docs

    static let guideURI = "cutpad://guide"

    static let pickerDoc = "When the profile shows in the knob hold+turn picker (settings.pickerMode=smart): auto (default) = always for manual profiles (no apps), app for app-bound ones; always; app = only while one of its apps is frontmost; never (still reachable by profile actions and app auto-select)."

    static let instructions = """
        CutPad is a 6-key + knob macropad with an OLED. Profiles (one per app, auto-selected by the frontmost app's bundle ID) hold 6 keys in a 3x2 grid (slots 1 2 3 / 4 5 6) and a knob. Workflow: cutpad_status → cutpad_list_profiles → cutpad_get_profile → cutpad_set_key / cutpad_set_knob → cutpad_validate → cutpad_sync. Edits save on the Mac; call cutpad_sync once after a batch of edits to apply them to the pad (not automatic by default); cutpad_undo reverts the last change. Disabled profiles (enabled=false) stay on the Mac but aren't on the pad. Labels ≤6 chars, toasts ≤10, knob label ≤7, profile names ≤10, uppercase ASCII. Read resource cutpad://guide for the full schema.
        """

    static let guide = """
        # CutPad guide for agents

        ## Concepts
        - **Profile**: `{id, name, apps, color, enabled, picker, onEnter, knob, keys[6]}`. `id` is [a-z0-9-] ≤24; `name` ≤10 chars (OLED header).
          `apps` are bundle-ID prefixes; the pad switches to the profile when such an app is frontmost. `[]` = manual only.
          `settings.fallbackProfile` is used when no profile matches (it must be enabled).
          `enabled` (default true; omitted when true): false keeps the profile on the Mac but it is NOT sent to the pad, so
          keys, meetings and profile actions can't reach it there. Toggle with cutpad_update_profile {id, enabled}.
          `picker` (default "auto"; omitted when auto): when the profile shows in the knob hold+turn picker:
          "auto" = "always" for manual profiles (no apps), "app" for app-bound ones; "always"; "app" = only while one of
          its apps is frontmost; "never". The profile on screen is always listed. With `settings.pickerMode` "all" every
          enabled profile is listed.
        - **Slots**: keys 1-6, row-major `1 2 3 / 4 5 6`, plus `knob`.
        - **Key**: `{label ≤6, toast ≤10, tap: Action, hold: null|{name, left, right}, confirm: bool, bind: null|"mic"|"cam"|"speaker"|"clock", double: null|Action, doubleToast ≤10}`.
          With `hold`, holding the key and turning the knob scrubs (tap then fires on release). `confirm` needs a double tap.
          `double` is a double-click action: two taps within `settings.doubleTapMs` fire it (toast `doubleToast`, empty = "<LABEL> X2");
          a single tap on such a key fires after that window. `double` and `confirm` can't be combined.
          `bind` makes the label live (mic/cam/speaker mute state, clock).
        - **Knob**: `{label ≤7, turn: {left, right, fastLeft|null, fastRight|null}, press: Action, doublePress: null|Action}`.
          `doublePress` fires on a double press of the knob (a single press then waits `doubleTapMs`).
        - Text is uppercase ASCII on the OLED.
        - **Settings** (cutpad_set_settings, global): brightness 0-1, fastSpinMs, knobTapMs, doubleTapMs (150-800, default 300:
          double-click window from the first release to the second press), fallbackProfile, autoMeeting,
          meetingUrls {host: profile}, meetingDefault, pickerMode ("smart" default | "all", see picker above). Screen: `screenDimSec` (idle seconds before the OLED dims, default 30),
          `screenSleepSec` (before the screensaver starts, 120), `screenOffSec` (before the panel turns fully off, 1800);
          0 = never, keep dim <= sleep <= off. `screenSaver`: "snake" | "bounce" | "stars" | "life" | "matrix" | "pong" | "lines" | "fireworks" | "about" (made by Abhiram + live device facts) | "cycle" | "off"; `macSleepScreen` (same names, default "about"): shown while the Mac's display sleeps or it is locked. `bootAnimation` and
          `ledSleep` (LED off while asleep) are booleans. A key or knob press while asleep only wakes the screen.
          The app also puts the pad to sleep when the Mac's display sleeps or the screen locks, and wakes it after.

        ## Actions
        - `{"type":"keys","keys":["CMD","SHIFT","FOUR"]}` key chord
        - `{"type":"media","code":"PLAY_PAUSE"}` (PLAY_PAUSE SCAN_NEXT_TRACK SCAN_PREVIOUS_TRACK STOP MUTE VOLUME_INCREMENT VOLUME_DECREMENT BRIGHTNESS_INCREMENT BRIGHTNESS_DECREMENT)
        - `{"type":"text","text":"hello"}` typed by the pad (ASCII)
        - `{"type":"shuttle","step":1}` J/K/L shuttle (1, -1, 0 = stop)
        - `{"type":"profile","to":"next"}` next, prev or a profile id
        - `{"type":"multi","steps":[…],"delayMs":40}`
        - `{"type":"host","action":"open_app","arg":"com.apple.Music"}`; host actions: open_app, open_url, shell (/bin/zsh -lc), applescript, shortcut (Shortcuts.app name), mic_toggle, mic_mute, mic_unmute, meeting_cam, meeting_hand, meeting_leave.
        - `{"type":"none"}`

        Key names: CMD OPT SHIFT CTRL, A-Z, ZERO-NINE, F1-F12, ENTER ESCAPE BACKSPACE DELETE(forward) TAB SPACE MINUS EQUALS LEFT_BRACKET RIGHT_BRACKET BACKSLASH SEMICOLON QUOTE GRAVE_ACCENT COMMA PERIOD FORWARD_SLASH LEFT_ARROW RIGHT_ARROW UP_ARROW DOWN_ARROW HOME END PAGE_UP PAGE_DOWN.
        The tools also take friendly specs: "cmd+shift+4", "media:volume_up", "text:hi", "open:Figma", "url:https://…", "shell:…", "profile:next", "none".

        ## Safety
        - `shell` and `applescript` actions run arbitrary code when the key is pressed; only add them when the user asked.
        - Deleting or replacing profiles is undoable with cutpad_undo; prefer single-slot edits.
        - Edits save on the Mac only; run cutpad_sync after a batch of edits (including enabling/disabling profiles) to apply them to the pad.
        """
}
