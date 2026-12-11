// Self-test for the Control API (ControlServer + ControlMethods). Called from SelfTest.runAll.
// Starts the server on a scratch socket against a scratch ProfileStore and drives every method
// as a socket client. Never touches the real control.sock, profiles, drive or pad:
//   CUTPAD_CONTROL_TEST_DIR  scratch dir (default: <selftest tmp>/control); profiles.json,
//                            drive/ and control.sock live there.
import AppKit
import CutPadSystem
import Foundation

extension SelfTest {
    /// Blocking line client; only ever used off the main thread.
    final class ControlTestClient: @unchecked Sendable {
        let fd: Int32
        private var buf = Data()
        private var nextID = 1

        init?(path: String) {
            let s = socket(AF_UNIX, SOCK_STREAM, 0)
            guard s >= 0 else { return nil }
            var tv = timeval(tv_sec: 15, tv_usec: 0)
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var one: Int32 = 1
            setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            guard ControlServer.withAddress(path, { connect(s, $0, $1) }) == 0 else { Darwin.close(s); return nil }
            fd = s
        }

        func sendRaw(_ d: Data) -> Bool {
            var off = 0
            while off < d.count {
                let n = d.withUnsafeBytes { write(fd, $0.baseAddress! + off, d.count - off) }
                if n <= 0 { return false }
                off += n
            }
            return true
        }

        func readLine() -> Data? {
            var chunk = [UInt8](repeating: 0, count: 65536)
            while true {
                if let nl = buf.firstIndex(of: 0x0A) {
                    let line = Data(buf[buf.startIndex..<nl])
                    buf = Data(buf[(nl + 1)...])
                    return line
                }
                let n = read(fd, &chunk, chunk.count)
                if n <= 0 { return nil }
                buf.append(contentsOf: chunk[0..<n])
            }
        }

        /// True once the server has closed the connection (read returns 0).
        func readEOF() -> Bool {
            var c: UInt8 = 0
            return read(fd, &c, 1) == 0
        }

        func call(_ method: String, _ params: [String: Any]? = nil) -> [String: Any] {
            let id = nextID; nextID += 1
            var req: [String: Any] = ["id": id, "method": method]
            if let params { req["params"] = params }
            guard var d = try? JSONSerialization.data(withJSONObject: req) else { return ["_error": "encode"] }
            d.append(0x0A)
            guard sendRaw(d), let line = readLine(),
                  let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] else { return ["_error": "io"] }
            if (o["id"] as? Int) != id { return ["_error": "id mismatch \(o)"] }
            return o
        }

        func close() { Darwin.close(fd) }
    }

    static func bg<T>(_ f: @escaping () -> T) async -> T {
        let box = UncheckedBox(f)
        let r: UncheckedBox<T> = await withCheckedContinuation { c in
            DispatchQueue.global().async { c.resume(returning: UncheckedBox(box.value())) }
        }
        return r.value
    }

    static func controlTests(_ tmp: URL) async {
        let env = ProcessInfo.processInfo.environment
        let dir = env["CUTPAD_CONTROL_TEST_DIR"].map { URL(fileURLWithPath: $0) } ?? tmp.appendingPathComponent("control")
        let fm = FileManager.default
        try? fm.removeItem(at: dir)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let sockPath = dir.appendingPathComponent("control.sock").path
        guard sockPath != ControlServer.realSocketPath else { check(false, "control: refusing the real socket path"); return }
        let drive = dir.appendingPathComponent("drive")
        let suite = "cutpad-selftest-control-\(getpid())"
        let defs = UserDefaults(suiteName: suite)!
        defs.removePersistentDomain(forName: suite)
        defer { defs.removePersistentDomain(forName: suite) }

        guard let dev = FakeDevice() else { check(false, "openpty"); return }
        defer { dev.close() }
        let store = ProfileStore(fileURL: dir.appendingPathComponent("profiles.json"))
        let link = DeviceLink(portOverride: dev.slavePath)   // a pty, never the real pad; started later
        let model = AppModel(store: store, link: link, meeting: MeetingMonitor(), sync: DeviceSync(driveOverride: drive),
                             bridge: MeetingBridge(port: 1), output: OutputVolumeMonitor(), defaults: defs)
        defer { link.stop() }

        // Stale socket left by a crashed run: start() must replace it.
        let stale = socket(AF_UNIX, SOCK_STREAM, 0)
        _ = ControlServer.withAddress(sockPath) { bind(stale, $0, $1) }
        Darwin.close(stale)
        check(fm.fileExists(atPath: sockPath), "control: stale socket file prepared")

        let server = ControlServer()
        check(server.start(model: model, path: sockPath), "control: server starts (stale socket replaced)")
        defer { server.stop() }
        var st = stat()
        check(lstat(sockPath, &st) == 0 && (st.st_mode & 0o777) == 0o600 && (st.st_mode & S_IFMT) == S_IFSOCK,
              "control: socket is mode 0600", String(st.st_mode, radix: 8))
        let second = ControlServer()
        check(!second.start(model: model, path: sockPath), "control: a second server refuses a live socket")

        guard let c = await bg({ ControlTestClient(path: sockPath) }) else { check(false, "control: client connects"); return }
        defer { c.close() }
        func rpc(_ m: String, _ p: [String: Any]? = nil) async -> [String: Any] { await bg { c.call(m, p) } }
        func result(_ r: [String: Any]) -> Any? { r["result"] }
        func code(_ r: [String: Any]) -> Int? { (r["error"] as? [String: Any])?["code"] as? Int }
        func dict(_ r: [String: Any]) -> [String: Any] { (r["result"] as? [String: Any]) ?? [:] }

        // status
        var r = await rpc("status")
        let pad = dict(r)["pad"] as? [String: Any]
        check((dict(r)["app"] as? [String: Any])?["version"] != nil && pad?["connected"] as? Bool == false
              && (dict(r)["sync"] as? [String: Any])?["state"] is String, "control: status", "\(r)")

        // profiles.list / get
        r = await rpc("profiles.list")
        let list = (result(r) as? [[String: Any]]) ?? []
        check(list.count == store.doc.profiles.count && list.first?["onPad"] is Bool, "control: profiles.list", "\(r)")
        let firstID = store.doc.profiles[0].id
        r = await rpc("profiles.get", ["id": firstID])
        check(dict(r)["id"] as? String == firstID && (dict(r)["keys"] as? [Any])?.count == 6, "control: profiles.get")
        r = await rpc("profiles.get", ["id": "nope"])
        check(code(r) == 1, "control: profiles.get unknown → 1", "\(r)")
        r = await rpc("profiles.get", [:])
        check(code(r) == -32602, "control: missing param → -32602", "\(r)")

        // profiles.create from a template
        r = await rpc("profiles.create", ["name": "TESTAPP", "template": "template.media", "apps": ["com.example.test"]])
        let tid = dict(r)["id"] as? String ?? ""
        let tpl = PresetCatalog.shared.template(id: "template.media")
        check(tid == "testapp" && store.profile(id: tid)?.keys == tpl?.keys && store.profile(id: tid)?.apps == ["com.example.test"],
              "control: profiles.create from template", "\(r)")
        r = await rpc("profiles.create", ["name": "TESTAPP"])
        check(dict(r)["id"] as? String == "testapp-2", "control: profiles.create makes the id unique", "\(r)")
        r = await rpc("profiles.create", ["name": "X", "template": "template.nope"])
        check(code(r) == 1, "control: unknown template → 1", "\(r)")

        // profiles.put: validation error, then a valid replace
        var bad = (await rpc("profiles.get", ["id": tid]))["result"] as? [String: Any] ?? [:]
        bad["name"] = "MUCH TOO LONG NAME"
        r = await rpc("profiles.put", ["profile": bad])
        let det = (r["error"] as? [String: Any])?["details"] as? [[String: Any]]
        check(code(r) == 2 && det?.first?["message"] is String && det?.first?["profile"] as? String == tid
              && store.profile(id: tid)?.name == "TESTAPP", "control: profiles.put invalid → 2 with details", "\(r)")
        var good = bad; good["name"] = "TESTAPP"; good["color"] = "#112233"
        r = await rpc("profiles.put", ["profile": good])
        check(dict(r)["id"] as? String == tid && dict(r)["warnings"] is [Any] && store.profile(id: tid)?.color == "#112233",
              "control: profiles.put replace", "\(r)")
        r = await rpc("profiles.put", ["profile": ["id": 5]])
        check(code(r) == -32602, "control: profiles.put undecodable → -32602", "\(r)")

        // presets.list
        r = await rpc("presets.list", ["kind": "key", "query": "play"])
        let keyPresets = (result(r) as? [[String: Any]]) ?? []
        check(!keyPresets.isEmpty && keyPresets.allSatisfy { $0["kind"] as? String == "key" && $0["label"] is String },
              "control: presets.list kind=key query", "\(r)")
        r = await rpc("presets.list", ["kind": "template"])
        check(((result(r) as? [[String: Any]]) ?? []).contains { $0["id"] as? String == "template.media" }, "control: presets.list templates")
        r = await rpc("presets.list", ["kind": "knob", "limit": 3])
        check(((result(r) as? [[String: Any]]) ?? []).count == 3, "control: presets.list knob limit")

        // slots.set by preset / by key JSON / label override / knob preset / dynamic app preset
        let presetID = keyPresets.first?["id"] as? String ?? "media.playpause"
        let preset = PresetCatalog.shared.keyPreset(id: presetID)
        r = await rpc("slots.set", ["profile": tid, "slot": 1, "preset": presetID])
        check(preset != nil && store.profile(id: tid)?.keys[0] == preset?.key && dict(r)["label"] as? String == preset?.key.label,
              "control: slots.set preset", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": "2", "key": ["tap": ["type": "keys", "keys": ["CMD", "Z"]]]])
        let undoAction = Action.keys(["CMD", "Z"])
        check(store.profile(id: tid)?.keys[1].tap == undoAction && dict(r)["label"] as? String == LabelSuggest.label(for: undoAction)
              && dict(r)["toast"] as? String == LabelSuggest.toast(for: undoAction) && !(dict(r)["label"] as? String ?? "").isEmpty,
              "control: slots.set key JSON → label suggested", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": "B2", "label": "OOPS"])
        check(store.profile(id: tid)?.keys[1].label == "OOPS" && store.profile(id: tid)?.keys[1].tap == undoAction,
              "control: slots.set label override", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": 3, "preset": "app:com.apple.Music", "label": "TUNES"])
        check(store.profile(id: tid)?.keys[2].tap == .host("open_app", arg: "com.apple.Music") && dict(r)["label"] as? String == "TUNES",
              "control: slots.set dynamic app preset + label", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": "knob", "preset": "knob.scroll"])
        check(store.profile(id: tid)?.knob == PresetCatalog.shared.knobPreset(id: "knob.scroll")?.knob, "control: slots.set knob preset", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": 1, "preset": "knob.scroll"])
        check(code(r) == -32602, "control: knob preset on a key → -32602", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": 1, "label": "TOOLONGLABEL"])
        check(code(r) == 2, "control: slots.set too-long label → 2", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": 7, "label": "X"])
        check(code(r) == -32602, "control: bad slot → -32602", "\(r)")
        r = await rpc("slots.get", ["profile": tid, "slot": 2])
        check(dict(r)["label"] as? String == "OOPS", "control: slots.get", "\(r)")

        // Double click: key.double / doubleToast and knob.doublePress through slots.set / slots.get.
        let dbl = Action.keys(["CMD", "SHIFT", "Z"])
        r = await rpc("slots.set", ["profile": tid, "slot": 4, "key": [
            "label": "UNDO", "tap": ["type": "keys", "keys": ["CMD", "Z"]],
            "double": ["type": "keys", "keys": ["CMD", "SHIFT", "Z"]], "doubleToast": "REDO"]])
        check(store.profile(id: tid)?.keys[3].double == dbl && store.profile(id: tid)?.keys[3].doubleToast == "REDO"
              && (dict(r)["double"] as? [String: Any])?["type"] as? String == "keys" && dict(r)["doubleToast"] as? String == "REDO",
              "control: slots.set key with double", "\(r)")
        r = await rpc("slots.get", ["profile": tid, "slot": 4])
        check((dict(r)["double"] as? [String: Any])?["keys"] as? [String] == ["CMD", "SHIFT", "Z"] && dict(r)["doubleToast"] as? String == "REDO",
              "control: slots.get returns double", "\(r)")
        r = await rpc("slots.get", ["profile": tid, "slot": 5])
        check(dict(r)["double"] is NSNull && dict(r)["doubleToast"] as? String == "", "control: slots.get spells out unset double", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": 4, "label": "UNDO2"])
        check(store.profile(id: tid)?.keys[3].double == dbl && store.profile(id: tid)?.keys[3].label == "UNDO2",
              "control: slots.set label keeps double", "\(r)")
        var withConfirm = (await rpc("slots.get", ["profile": tid, "slot": 4]))["result"] as? [String: Any] ?? [:]
        withConfirm["confirm"] = true
        r = await rpc("slots.set", ["profile": tid, "slot": 4, "key": withConfirm])
        check(code(r) == 2 && store.profile(id: tid)?.keys[3].confirm == false, "control: double + confirm → 2", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": 4, "key": ["tap": ["type": "none"], "double": ["type": "none"], "doubleToast": "WAY TOO LONG"]])
        check(code(r) == 2, "control: doubleToast > 10 → 2", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": "knob", "knob": [
            "label": "SCROLL", "turn": ["left": ["type": "none"], "right": ["type": "none"]], "press": ["type": "media", "code": "PLAY_PAUSE"],
            "doublePress": ["type": "media", "code": "MUTE"]]])
        check(store.profile(id: tid)?.knob.doublePress == .media("MUTE")
              && (dict(r)["doublePress"] as? [String: Any])?["code"] as? String == "MUTE", "control: slots.set knob with doublePress", "\(r)")
        r = await rpc("slots.set", ["profile": tid, "slot": "knob", "label": "SCR"])
        r = await rpc("slots.get", ["profile": tid, "slot": "knob"])
        check((dict(r)["doublePress"] as? [String: Any])?["code"] as? String == "MUTE" && dict(r)["label"] as? String == "SCR",
              "control: slots.get knob keeps doublePress", "\(r)")
        r = await rpc("slots.swap", ["profile": tid, "a": 4, "b": 5])
        check(store.profile(id: tid)?.keys[4].double == dbl && store.profile(id: tid)?.keys[3].double == nil, "control: slots.swap moves double")
        r = await rpc("slots.clear", ["profile": tid, "slot": 5])
        check(store.profile(id: tid)?.keys[4] == Key(), "control: slots.clear drops double")
        r = await rpc("settings.set", ["settings": ["doubleTapMs": 450]])
        check(dict(r)["doubleTapMs"] as? Int == 450 && store.doc.settings.doubleTapMs == 450, "control: settings.set doubleTapMs", "\(r)")
        r = await rpc("settings.set", ["settings": ["doubleTapMs": 900]])
        check(code(r) == 2 && store.doc.settings.doubleTapMs == 450, "control: settings.set doubleTapMs 900 → 2", "\(r)")

        // Enabled profiles + knob picker: get always returns them, put accepts them, list shows them.
        r = await rpc("profiles.get", ["id": tid])
        check(dict(r)["enabled"] as? Bool == true && dict(r)["picker"] as? String == "auto", "control: profiles.get has enabled / picker", "\(r)")
        var off = dict(r); off["enabled"] = false; off["picker"] = "app"
        r = await rpc("profiles.put", ["profile": off])
        check(store.profile(id: tid)?.enabled == false && store.profile(id: tid)?.picker == "app", "control: profiles.put enabled false / picker app", "\(r)")
        r = await rpc("profiles.get", ["id": tid])
        check(dict(r)["enabled"] as? Bool == false && dict(r)["picker"] as? String == "app", "control: profiles.get returns enabled false", "\(r)")
        var noFlags = dict(r); noFlags.removeValue(forKey: "enabled"); noFlags.removeValue(forKey: "picker"); noFlags["color"] = "#223344"
        r = await rpc("profiles.put", ["profile": noFlags])
        check(store.profile(id: tid)?.enabled == false && store.profile(id: tid)?.picker == "app" && store.profile(id: tid)?.color == "#223344",
              "control: profiles.put without enabled / picker keeps them", "\(r)")
        r = await rpc("profiles.list")
        let row = ((result(r) as? [[String: Any]]) ?? []).first { $0["id"] as? String == tid }
        check(row?["enabled"] as? Bool == false && row?["onPad"] as? Bool == false && row?["picker"] as? String == "app"
              && row?["pickerEffective"] as? String == "app", "control: profiles.list has enabled / picker / onPad false", "\(row ?? [:])")
        var badPicker = noFlags; badPicker["picker"] = "sometimes"
        r = await rpc("profiles.put", ["profile": badPicker])
        check(code(r) == 2 && store.profile(id: tid)?.picker == "app", "control: profiles.put bad picker → 2", "\(r)")
        var on = noFlags; on["enabled"] = true; on["picker"] = "auto"
        r = await rpc("profiles.put", ["profile": on])
        check(store.profile(id: tid)?.enabled == true && store.profile(id: tid)?.picker == "auto", "control: profiles.put enabled true", "\(r)")
        r = await rpc("settings.set", ["settings": ["pickerMode": "all"]])
        check(dict(r)["pickerMode"] as? String == "all" && store.doc.settings.pickerMode == "all", "control: settings.set pickerMode all", "\(r)")
        r = await rpc("settings.set", ["settings": ["pickerMode": "most"]])
        check(code(r) == 2 && store.doc.settings.pickerMode == "all", "control: settings.set pickerMode bad → 2", "\(r)")
        r = await rpc("settings.set", ["settings": ["pickerMode": 3]])
        check(code(r) == 2 && store.doc.settings.pickerMode == "all", "control: settings.set pickerMode non-string → 2", "\(r)")
        r = await rpc("settings.set", ["settings": ["pickerMode": "smart"]])
        check(store.doc.settings.pickerMode == "smart", "control: settings.set pickerMode smart", "\(r)")

        // swap / clear
        let k0 = store.profile(id: tid)!.keys[0], k1 = store.profile(id: tid)!.keys[1]
        r = await rpc("slots.swap", ["profile": tid, "a": 1, "b": 2])
        check(dict(r)["swapped"] as? Bool == true && store.profile(id: tid)!.keys[0] == k1 && store.profile(id: tid)!.keys[1] == k0,
              "control: slots.swap", "\(r)")
        r = await rpc("slots.swap", ["profile": tid, "a": 1, "b": "knob"])
        check(code(r) == -32602, "control: slots.swap knob → -32602")
        r = await rpc("slots.clear", ["profile": tid, "slot": 3])
        check(dict(r)["cleared"] as? Bool == true && store.profile(id: tid)!.keys[2] == Key(), "control: slots.clear", "\(r)")

        // apps.list
        r = await rpc("apps.list", ["limit": 5])
        let apps = (result(r) as? [[String: Any]]) ?? []
        check(apps.count <= 5 && apps.allSatisfy { $0["bundleID"] is String && $0["name"] is String && $0["path"] is String },
              "control: apps.list", "\(r)")
        r = await rpc("apps.list", ["query": "zzzz-no-such-app-zzzz"])
        check((result(r) as? [Any])?.isEmpty == true, "control: apps.list query")

        // validate
        r = await rpc("validate")
        check((dict(r)["errors"] as? [Any])?.isEmpty == true && dict(r)["warnings"] is [Any], "control: validate current", "\(r)")
        r = await rpc("validate", ["doc": ["profiles": [["id": "BAD ID", "name": "X", "keys": []]]]])
        check(((dict(r)["errors"] as? [Any])?.count ?? 0) >= 2, "control: validate given doc", "\(r)")

        // settings
        r = await rpc("settings.get")
        check(dict(r)["fallbackProfile"] is String, "control: settings.get")
        r = await rpc("settings.set", ["settings": ["brightness": 0.5]])
        check(dict(r)["brightness"] as? Double == 0.5 && store.doc.settings.brightness == 0.5, "control: settings.set", "\(r)")
        r = await rpc("settings.set", ["settings": ["brightness": 3]])
        check(code(r) == 2, "control: settings.set invalid → 2", "\(r)")
        r = await rpc("settings.set", ["settings": ["screenSaver": "stars", "screenSleepSec": 300, "bootAnimation": false]])
        check(dict(r)["screenSaver"] as? String == "stars" && store.doc.settings.screenSleepSec == 300
              && !store.doc.settings.bootAnimation, "control: settings.set screen keys", "\(r)")
        r = await rpc("settings.set", ["settings": ["screenSaver": "toaster"]])
        check(code(r) == 2, "control: settings.set bad screenSaver → 2", "\(r)")
        r = await rpc("settings.set", ["settings": ["screenDimSec": "30"]])
        check(code(r) != nil && store.doc.settings.screenDimSec == 30, "control: settings.set screenDimSec wrong type rejected", "\(r)")
        r = await rpc("settings.set", ["settings": ["ledSleep": 1.5]])
        check(code(r) != nil, "control: settings.set ledSleep wrong type rejected", "\(r)")
        r = await rpc("settings.set", ["settings": ["nope": 1]])
        check(code(r) == -32602, "control: settings.set unknown key → -32602")

        // export / import round trip
        r = await rpc("export", ["ids": [tid]])
        let exported = dict(r)
        check((exported["profiles"] as? [Any])?.count == 1 && exported["settings"] != nil, "control: export", "\(r)")
        let countBefore = store.doc.profiles.count
        r = await rpc("import", ["doc": exported])
        let newIDs = dict(r)["ids"] as? [String] ?? []
        check(newIDs.count == 1 && newIDs[0] != tid && store.doc.profiles.count == countBefore + 1
              && store.profile(id: newIDs[0])?.keys == store.profile(id: tid)?.keys, "control: import (ids renamed)", "\(r)")
        r = await rpc("import", ["doc": exported, "replace": true])
        check(dict(r)["ids"] as? [String] == [tid] && store.doc.profiles.count == countBefore + 1, "control: import replace", "\(r)")
        r = await rpc("import", ["doc": ["nope": 1]])
        check(code(r) == -32602, "control: import bad doc → -32602", "\(r)")

        // rename: references follow
        r = await rpc("slots.set", ["profile": firstID, "slot": 6, "key": ["label": "GO", "tap": ["type": "profile", "to": tid]]])
        _ = await rpc("settings.set", ["settings": ["meetingDefault": tid]])
        r = await rpc("profiles.rename", ["id": tid, "newId": "renamed", "name": "RENAMED"])
        check(dict(r)["id"] as? String == "renamed" && store.profile(id: "renamed")?.name == "RENAMED" && store.profile(id: tid) == nil
              && store.profile(id: firstID)?.keys[5].tap == .profile("renamed") && store.doc.settings.meetingDefault == "renamed",
              "control: profiles.rename updates references", "\(r)")
        r = await rpc("profiles.rename", ["id": "renamed", "newId": firstID])
        check(code(r) == 2, "control: rename onto a used id → 2", "\(r)")

        // move / delete
        r = await rpc("profiles.move", ["id": "renamed", "index": 0])
        check((dict(r)["order"] as? [String])?.first == "renamed" && store.doc.profiles[0].id == "renamed", "control: profiles.move", "\(r)")
        r = await rpc("profiles.move", ["id": "renamed", "index": 999])
        check(code(r) == -32602, "control: profiles.move bad index → -32602")
        r = await rpc("profiles.delete", ["id": "renamed"])
        check(code(r) == 2 && store.profile(id: "renamed") != nil, "control: delete a referenced profile → 2", "\(r)")
        let victim = newIDs.first ?? "x"
        r = await rpc("profiles.delete", ["id": victim])
        check(dict(r)["deleted"] as? Bool == true && store.profile(id: victim) == nil, "control: profiles.delete", "\(r)")

        // undo (API snapshot stack)
        r = await rpc("undo")
        check(dict(r)["undone"] as? Bool == true && store.profile(id: victim) != nil, "control: undo restores the deleted profile", "\(r)")
        r = await rpc("undo")
        check(dict(r)["undone"] as? Bool == true && store.doc.profiles[0].id != "renamed", "control: undo again (move)", "\(r)")

        // sync: no drive → 3, then a scratch drive → synced
        r = await rpc("sync")
        check(code(r) == 3, "control: sync without the drive → 3", "\(r)")
        try? fm.createDirectory(at: drive, withIntermediateDirectories: true)
        try? "Adafruit CircuitPython 10.2.1".write(to: drive.appendingPathComponent("boot_out.txt"), atomically: true, encoding: .utf8)
        r = await rpc("sync", ["wait": true, "timeout": 2])
        let onDrive = (try? Data(contentsOf: drive.appendingPathComponent("profiles.json"))).flatMap { try? ProfileCoding.decode($0) }
        check(dict(r)["state"] as? String == "synced" && onDrive.map { AppModel.sameContent($0, store.doc.padDoc) } == true
              && onDrive?.profiles.allSatisfy(\.enabled) == true,
              "control: sync writes the (scratch) drive (enabled profiles only)", "\(r)")
        r = await rpc("profiles.list")
        check(((result(r) as? [[String: Any]]) ?? []).allSatisfy { $0["onPad"] as? Bool == ($0["enabled"] as? Bool) },
              "control: onPad after sync (enabled profiles on, disabled off)")

        // pad.show: not connected → 3; with the fake pad → PROFILE line
        r = await rpc("pad.show", ["profile": firstID])
        check(code(r) == 3, "control: pad.show without a pad → 3", "\(r)")
        link.start()
        _ = await waitUntil(3) { link.connected }
        r = await rpc("pad.show", ["profile": firstID])
        let sawProfile = await waitUntil(2) { dev.lines.contains("PROFILE \(firstID)") }
        check(dict(r)["shown"] as? String == firstID && sawProfile,
              "control: pad.show sends PROFILE", "\(r) \(dev.lines)")

        // malformed / unknown / bad request shapes
        r = await bg { () -> [String: Any] in
            _ = c.sendRaw(Data("{not json\n".utf8))
            return c.readLine().flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        }
        check(code(r) == -32700, "control: malformed line → -32700", "\(r)")
        r = await rpc("no.such.method")
        check(code(r) == -32601, "control: unknown method → -32601", "\(r)")
        r = await rpc("status")
        check(r["result"] != nil, "control: connection still usable after errors")

        // Pipelined requests on one connection: replies in order.
        r = await bg { () -> [String: Any] in
            var batch = ""
            for i in 100..<110 { batch += "{\"id\":\(i),\"method\":\"profiles.list\"}\n" }
            _ = c.sendRaw(Data(batch.utf8))
            var ids: [Int] = []
            for _ in 0..<10 {
                if let l = c.readLine(), let o = (try? JSONSerialization.jsonObject(with: l)) as? [String: Any], let i = o["id"] as? Int { ids.append(i) }
            }
            return ["ids": ids]
        }
        check(r["ids"] as? [Int] == Array(100..<110), "control: pipelined replies keep their order", "\(r)")

        // Two concurrent clients (reads and edits interleaved).
        let before = store.doc.profiles.count
        async let a: [Bool] = bg {
            guard let x = ControlTestClient(path: sockPath) else { return [false] }
            defer { x.close() }
            var ok: [Bool] = []
            for i in 0..<15 { ok.append(x.call(i % 3 == 0 ? "profiles.create" : "status", ["name": "CA\(i)"])["result"] != nil) }
            return ok
        }
        async let b: [Bool] = bg {
            guard let x = ControlTestClient(path: sockPath) else { return [false] }
            defer { x.close() }
            var ok: [Bool] = []
            for i in 0..<15 { ok.append(x.call(i % 3 == 0 ? "profiles.create" : "profiles.list", ["name": "CB\(i)"])["result"] != nil) }
            return ok
        }
        let (ra, rb) = await (a, b)
        check(ra.count == 15 && rb.count == 15 && (ra + rb).allSatisfy { $0 } && store.doc.profiles.count == before + 10,
              "control: two concurrent clients", "\(ra) \(rb) \(store.doc.profiles.count - before)")

        // Request over the size cap → -32600 and the connection is closed.
        r = await bg { () -> [String: Any] in
            guard let x = ControlTestClient(path: sockPath) else { return [:] }
            defer { x.close() }
            _ = x.sendRaw(Data(repeating: 0x41, count: ControlServer.maxRequestBytes + 10))
            let o = x.readLine().flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
            return ["reply": o, "eof": x.readEOF()]
        }
        check(code((r["reply"] as? [String: Any]) ?? [:]) == -32600 && r["eof"] as? Bool == true,
              "control: oversized request refused and closed", "\(r)")

        // Last request without a trailing newline (nc -U style) is still answered.
        r = await bg { () -> [String: Any] in
            guard let x = ControlTestClient(path: sockPath) else { return [:] }
            defer { x.close() }
            _ = x.sendRaw(Data(#"{"id":"s","method":"status"}"#.utf8))
            shutdown(x.fd, SHUT_WR)
            return x.readLine().flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } ?? [:]
        }
        check(r["id"] as? String == "s" && r["result"] != nil, "control: request at EOF without newline", "\(r)")

        server.stop()
        check(!fm.fileExists(atPath: sockPath), "control: stop removes the socket")
    }
}

extension ControlServer {
    /// The production path (ignores CUTPAD_CONTROL_SOCKET); tests must never use it.
    static var realSocketPath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CutPad/control.sock").path
    }
}
