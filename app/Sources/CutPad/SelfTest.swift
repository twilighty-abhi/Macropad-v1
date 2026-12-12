// Headless tests: `CutPad --selftest` (exit code 0 = all passed).
// Never touches the real pad or CIRCUITPY: uses an in-process pseudo-terminal as the
// device and temp dirs for the profiles file and the drive.
//   CUTPAD_SPEC_DEFAULT  path to spec/profiles.default.json (default: found from the source tree)
import AppKit
import Foundation
import SwiftUI
import CutPadSystem

@MainActor
enum SelfTest {
    private static var failures = 0
    private static var passes = 0

    static func check(_ ok: Bool, _ name: String, _ detail: @autoclosure () -> String = "") {
        if ok { passes += 1; print("  PASS  \(name)") }
        else { failures += 1; print("  FAIL  \(name) \(detail())") }
    }

    nonisolated static func runAndExit() -> Never {
        Task { @MainActor in
            await runAll()
            print("\n\(passes) passed, \(failures) failed")
            exit(failures == 0 ? 0 : 1)
        }
        RunLoop.main.run()
        exit(2)
    }

    static func runAll() async {
        MeetingTabControl.enabled = false
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cutpad-selftest-\(getpid())")
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        print("Model"); modelTests()
        print("Store"); storeTests(tmp)
        print("Sync"); syncTests(tmp)
        print("Protocol"); await protocolTests(tmp)
        print("Bridge"); await bridgeTests(tmp)
        print("Live state"); await liveStateTests(tmp)
        print("Device profiles"); await deviceProfilesTests(tmp)
        print("Serial sync"); await serialSyncTests(tmp)
        print("Enabled profiles"); enabledProfilesTests(tmp)
        print("Control"); await controlTests(tmp)   // Control API (ControlSelfTest.swift)
        print("Setup"); await setupTests(tmp)
        print("Library"); libraryTests()
        if let dir = ProcessInfo.processInfo.environment["CUTPAD_RENDER_DIR"] { renderMockups(to: URL(fileURLWithPath: dir)) }
    }

    /// Dev aid: renders the device mockup of every default profile to PNGs.
    static func renderMockups(to dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let model = AppModel(store: ProfileStore(fileURL: dir.appendingPathComponent("render-profiles.json")),
                             link: DeviceLink(portOverride: "/nonexistent"), meeting: MeetingMonitor(),
                             sync: DeviceSync(driveOverride: dir))
        for p in model.store.doc.profiles {
            let v = DeviceMockup(profile: p, selection: .constant(.key(1)), pressed: [4],
                                 overrides: model.bindValues(for: p), live: true)
                .padding(20).background(Color(white: 0.93))
            let r = ImageRenderer(content: v)
            r.scale = 2
            if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
               let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: dir.appendingPathComponent("mockup-\(p.id).png"))
            }
        }
        print("        rendered mockups to \(dir.path)")
        LibraryRender.render(to: dir, store: model.store)
    }

    static var specURL: URL {
        if let p = ProcessInfo.processInfo.environment["CUTPAD_SPEC_DEFAULT"] { return URL(fileURLWithPath: p) }
        #if DEBUG   // Sources/CutPad/SelfTest.swift -> repo/spec/profiles.default.json
        return URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("spec/profiles.default.json")
        #else       // release builds hold no source paths: relative to the current folder (app/ or the repo)
        let fm = FileManager.default
        return ["../spec/profiles.default.json", "spec/profiles.default.json"].map { URL(fileURLWithPath: $0) }
            .first { fm.fileExists(atPath: $0.path) } ?? URL(fileURLWithPath: "../spec/profiles.default.json")
        #endif
    }

    static func jsonEqual(_ a: Data, _ b: Data) -> Bool {
        guard let x = try? JSONSerialization.jsonObject(with: a) as? NSObject,
              let y = try? JSONSerialization.jsonObject(with: b) as? NSObject else { return false }
        return x.isEqual(y)
    }

    // MARK: Model

    /// Double click: key.double / doubleToast, knob.doublePress, settings.doubleTapMs.
    static func doubleClickTests() {
        let dec = JSONDecoder()
        // Old JSON without the fields → defaults; and an unset key/knob writes none of them.
        if let k = try? dec.decode(Key.self, from: Data(#"{"label":"A","tap":{"type":"none"}}"#.utf8)),
           let kn = try? dec.decode(Knob.self, from: Data(#"{"label":"VOL","press":{"type":"none"}}"#.utf8)),
           let s = try? dec.decode(Settings.self, from: Data(#"{"brightness":0.2}"#.utf8)) {
            check(k.double == nil && k.doubleToast == "" && kn.doublePress == nil && s.doubleTapMs == 300,
                  "double: missing fields → nil / \"\" / 300")
            let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
            let ks = (try? enc.encode(k)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            let ns = (try? enc.encode(kn)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            check(!ks.contains("double") && !ns.contains("doublePress"), "double: unset fields are not written", ks + " " + ns)
            let ss = (try? enc.encode(s)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            check(ss.contains(#""doubleTapMs":300"#), "double: doubleTapMs is always written", ss)
        } else {
            check(false, "double: decode old key/knob/settings")
        }
        // Explicit null decodes as unset.
        let nullKey = try? dec.decode(Key.self, from: Data(#"{"label":"A","double":null,"doubleToast":""}"#.utf8))
        check(nullKey != nil && nullKey?.double == nil, "double: explicit null → nil")
        // Round trip with values set.
        var k = Key(label: "UNDO", toast: "UNDO", tap: .keys(["CMD", "Z"]))
        k.double = .keys(["CMD", "SHIFT", "Z"]); k.doubleToast = "REDO"
        let kn = Knob(label: "VOL", turn: Turn(), press: .media("PLAY_PAUSE"), doublePress: .media("MUTE"))
        var st = Settings(); st.doubleTapMs = 450
        let rtK = (try? JSONEncoder().encode(k)).flatMap { try? dec.decode(Key.self, from: $0) }
        let rtN = (try? JSONEncoder().encode(kn)).flatMap { try? dec.decode(Knob.self, from: $0) }
        let rtS = (try? JSONEncoder().encode(st)).flatMap { try? dec.decode(Settings.self, from: $0) }
        check(rtK == k && rtN == kn && rtS == st, "double: key / knob / settings round-trip")
        check(Key(label: "UNDO").effectiveDoubleToast == "UNDO X2" && Key(label: "LONGER").effectiveDoubleToast == "LONGER X2"
              && k.effectiveDoubleToast == "REDO", "double: effective toast")

        // Validation.
        var p = Profile.blank(id: "dbl", name: "DBL")
        var doc = ProfilesDoc(settings: Settings(), profiles: [p])
        doc.settings.fallbackProfile = "dbl"; doc.settings.meetingDefault = "dbl"; doc.settings.meetingUrls = [:]
        func errs(_ f: (inout ProfilesDoc) -> Void) -> [String] {
            var d = doc; f(&d)
            return Validator.validate(d).filter { $0.severity == .error }.map(\.message)
        }
        check(errs { _ in }.isEmpty, "double: blank profile validates", errs { _ in }.joined(separator: "; "))
        check(errs { $0.profiles[0].keys[0].double = .keys(["CMD", "Z"]) }.isEmpty, "double: key with double validates")
        let both = errs { $0.profiles[0].keys[0].double = .keys(["CMD", "Z"]); $0.profiles[0].keys[0].confirm = true }
        check(both.count == 1 && both[0].contains("confirm"), "double: double + confirm → error", both.joined(separator: "; "))
        check(!errs { $0.profiles[0].keys[0].double = .keys(["CMD", "Z"]); $0.profiles[0].keys[0].doubleToast = "ELEVEN CHAR" }.isEmpty,
              "double: doubleToast > 10 → error")
        check(!errs { $0.profiles[0].keys[0].double = .profile("nope") }.isEmpty, "double: double action is checked")
        check(!errs { $0.profiles[0].knob.doublePress = .profile("nope") }.isEmpty, "double: knob doublePress is checked")
        check(errs { $0.settings.doubleTapMs = 150 }.isEmpty && errs { $0.settings.doubleTapMs = 800 }.isEmpty,
              "double: doubleTapMs 150 / 800 ok")
        check(!errs { $0.settings.doubleTapMs = 149 }.isEmpty && !errs { $0.settings.doubleTapMs = 801 }.isEmpty,
              "double: doubleTapMs out of range → error")

        // Profile-id rewrites reach the double actions.
        p.keys[0].double = .profile("dbl"); p.knob.doublePress = .multi([.profile("dbl")], delayMs: nil)
        let rw = ProfileStore.rewriteProfileRefs(p, ["dbl": "dbl-2"])
        check(rw.keys[0].double == .profile("dbl-2") && rw.knob.doublePress == .multi([.profile("dbl-2")], delayMs: nil),
              "double: import rewrites profile refs in double actions")
        doc.profiles = [p]
        let ren = ControlMethods.renamingProfile(doc, from: "dbl", to: "dbl2")
        check(ren.profiles[0].keys[0].double == .profile("dbl2") && ren.profiles[0].knob.doublePress == .multi([.profile("dbl2")], delayMs: nil),
              "double: rename rewrites profile refs in double actions")
    }

    static func modelTests() {
        guard let spec = try? Data(contentsOf: specURL) else { check(false, "read \(specURL.path)"); return }
        do {
            let doc = try ProfileCoding.decode(spec)
            check(doc.profiles.count > 0, "decode spec default (\(doc.profiles.count) profiles)")
            let compact = try ProfileCoding.compact(doc)
            check(jsonEqual(spec, compact), "round trip compact is lossless")
            check(jsonEqual(spec, try ProfileCoding.pretty(doc)), "round trip pretty is lossless")
            check(try ProfileCoding.compact(ProfileCoding.decode(compact)) == compact, "re-encode is byte-stable")
            check(!String(decoding: compact, as: UTF8.self).contains("\n") &&
                  !String(decoding: compact, as: UTF8.self).contains(": "), "compact has no whitespace")
            let issues = Validator.validate(doc)
            check(!issues.contains { $0.severity == .error }, "default validates without errors",
                  issues.filter { $0.severity == .error }.map(\.message).joined(separator: "; "))
            var kinds = Set<ActionKind>()
            func walk(_ a: Action?) {
                guard let a else { return }
                kinds.insert(a.kind)
                if case .multi(let s, _) = a { s.forEach(walk) }
            }
            for p in doc.profiles {
                walk(p.onEnter); walk(p.knob.press); walk(p.knob.turn.left); walk(p.knob.turn.right)
                walk(p.knob.turn.fastLeft); walk(p.knob.turn.fastRight)
                walk(p.knob.doublePress)
                for k in p.keys { walk(k.tap); walk(k.hold?.left); walk(k.hold?.right); walk(k.double) }
            }
            print("        action kinds in default: \(kinds.map(\.rawValue).sorted())")
        } catch {
            check(false, "decode spec default", "\(error)")
        }
        // Every Action shape.
        let samples: [String] = [
            #"{"type":"none"}"#, #"{"keys":["CMD","A"],"type":"keys"}"#, #"{"code":"MUTE","type":"media"}"#,
            #"{"text":"hi","type":"text"}"#, #"{"step":-1,"type":"shuttle"}"#, #"{"to":"next","type":"profile"}"#,
            #"{"delayMs":40,"steps":[{"text":"a","type":"text"},{"to":"meet","type":"profile"}],"type":"multi"}"#,
            #"{"action":"mic_toggle","type":"host"}"#, #"{"action":"open_url","arg":"https://x.y/z","type":"host"}"#,
            #"{"foo":[1,2.5,null,true],"type":"future"}"#,
        ]
        for s in samples {
            let a = try? JSONDecoder().decode(Action.self, from: Data(s.utf8))
            check(a.map(ProfileCoding.compactAction) == s, "action \(s)", a.map(ProfileCoding.compactAction) ?? "decode failed")
        }
        // Screen settings: missing keys → defaults; present keys round-trip; validation.
        if let old = try? JSONDecoder().decode(Settings.self, from: Data(#"{"brightness":0.2}"#.utf8)) {
            check(old.bootAnimation && old.screenDimSec == 30 && old.screenSleepSec == 120 && old.screenSaver == "snake"
                  && old.screenOffSec == 1800 && old.ledSleep, "settings without screen keys get defaults")
            var s2 = old
            s2.bootAnimation = false; s2.screenDimSec = 0; s2.screenSleepSec = 300; s2.screenSaver = "stars"
            s2.screenOffSec = 0; s2.ledSleep = false
            let rt = (try? JSONEncoder().encode(s2)).flatMap { try? JSONDecoder().decode(Settings.self, from: $0) }
            check(rt == s2, "screen settings round-trip")
        } else {
            check(false, "decode settings without screen keys")
        }
        if var doc = try? ProfileCoding.decode(Data(contentsOf: specURL)) {
            func settingIssues(_ f: (inout Settings) -> Void) -> [Issue] {
                var d = doc; f(&d.settings)
                return Validator.validate(d).filter { $0.message.hasPrefix("Settings: screen") }
            }
            doc.settings = Settings()
            check(settingIssues { _ in }.isEmpty, "default screen settings validate cleanly")
            check(settingIssues { $0.screenSaver = "toaster" }.contains { $0.severity == .error }, "bad screenSaver → error")
            check(settingIssues { $0.screenSaver = "about" }.isEmpty, "screenSaver about is valid")
            check(Validator.validate({ var d = doc; d.settings.macSleepScreen = "toaster"; return d }()).contains { $0.message.contains("macSleepScreen") && $0.severity == .error }, "bad macSleepScreen → error")
            check(Settings().macSleepScreen == "about", "macSleepScreen defaults to about")
            check(settingIssues { $0.screenDimSec = 4000 }.contains { $0.severity == .error }, "screenDimSec out of range → error")
            check(settingIssues { $0.screenSleepSec = -1 }.contains { $0.severity == .error }, "screenSleepSec out of range → error")
            check(settingIssues { $0.screenOffSec = 90000 }.contains { $0.severity == .error }, "screenOffSec out of range → error")
            let order = settingIssues { $0.screenDimSec = 300; $0.screenSleepSec = 60; $0.screenOffSec = 30 }
            check(order.count == 2 && order.allSatisfy { $0.severity == .warning }, "dim > sleep > off → 2 warnings",
                  order.map(\.message).joined(separator: "; "))
            check(settingIssues { $0.screenDimSec = 300; $0.screenSleepSec = 0; $0.screenOffSec = 0 }.isEmpty,
                  "0 (never) skips order warnings")
        }
        doubleClickTests()
        // Bundled copy matches spec.
        if let u = ProfileStore.bundledDefaultURL(), let b = try? Data(contentsOf: u), let spec = try? Data(contentsOf: specURL) {
            check(jsonEqual(b, spec), "bundled default matches spec (\(u.path))")
        } else {
            check(false, "bundled default found")
        }
    }

    // MARK: Store

    static func storeTests(_ tmp: URL) {
        let f = tmp.appendingPathComponent("store/profiles.json")
        let s = ProfileStore(fileURL: f)
        check(FileManager.default.fileExists(atPath: f.path), "store seeds file on first run")
        var d = s.doc
        d.profiles[0].keys[0].label = "TOOLONG"
        d.profiles[1].id = d.profiles[0].id
        s.doc = d
        check(s.issues.contains { $0.message.contains("label is longer") }, "validation: label length")
        check(s.issues.contains { $0.message.contains("more than one profile") }, "validation: unique ids")
        d.profiles[0].keys.removeLast()
        s.doc = d
        check(s.issues.contains { $0.message.contains("exactly 6 keys") }, "validation: 6 keys")
        s.restoreDefaults(); s.saveNow()
        let ref = s.doc.profiles.first { $0.id == "meet" }
        if let ref { s.rename(uid: ref.uid, to: "meeting") }
        check(s.doc.settings.meetingDefault == "meeting" && !s.doc.settings.meetingUrls.values.contains("meet"),
              "rename rewrites references")
        s.saveNow()
        let again = ProfileStore(fileURL: f)
        check(again.doc.profiles.map(\.id) == s.doc.profiles.map(\.id), "store reloads saved file")
    }

    // MARK: Sync

    static func syncTests(_ tmp: URL) {
        let drive = tmp.appendingPathComponent("CIRCUITPY")
        try? FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try? "Adafruit CircuitPython 10.2.1 on 2025-01-01; Seeed XIAO RP2040".write(
            to: drive.appendingPathComponent("boot_out.txt"), atomically: true, encoding: .utf8)
        let sync = DeviceSync(driveOverride: drive)
        var doc = ProfileStore.bundledDefault()
        sync.refresh(doc: doc)
        check(sync.state == .missing, "sync state missing before first sync", "\(sync.state)")
        do {
            let url = try sync.sync(doc: doc)
            let written = try Data(contentsOf: URL(fileURLWithPath: url))
            check(written == (try ProfileCoding.compact(doc.padDoc)), "sync writes compact JSON (enabled profiles)")
            check(!FileManager.default.fileExists(atPath: drive.appendingPathComponent("profiles.json.tmp").path), "no .tmp left behind")
            check(sync.state == .inSync, "state in sync after write")
            doc.profiles[0].name = "CHANGED"
            sync.refresh(doc: doc)
            check(sync.state == .differs, "detects local change")
        } catch {
            check(false, "sync", "\(error)")
        }
    }

    // MARK: Serial sync (pad with a hidden drive, §3 PUT/GET)

    /// The pad side of PUT/GET, like firmware/padfs.py: holds profiles.json in memory.
    final class FakePadFS {
        private let lock = NSLock()
        private var _file: Data?
        var file: Data? { get { lock.lock(); defer { lock.unlock() }; return _file }
                          set { lock.lock(); _file = newValue; lock.unlock() } }
        var puts = 0
        var refuse: String?            // reply ERR PUT <refuse> instead of writing
        private var put: (size: Int, crc: UInt32, data: Data)?

        func handle(_ line: String, _ dev: FakeDevice) -> Bool {
            let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
            let arg = parts.count > 1 ? parts[1] : ""
            switch parts.first {
            case "GET":
                guard let f = file else { dev.send("FILE NONE"); return true }
                dev.send("FILE \(f.count) " + String(format: "%08x", CRC32.checksum(f)))
                var i = 0
                while i < f.count { let e = min(i + 384, f.count); dev.send("FILED " + f[i..<e].base64EncodedString()); i = e }
                dev.send("FILE END")
            case "PUT":
                let b = arg.split(separator: " ")
                put = (Int(b[0]) ?? -1, UInt32(b[1], radix: 16) ?? 0, Data())
            case "PUTD":
                if let d = Data(base64Encoded: arg) { put?.data.append(d) }
            case "PUTEND":
                guard let p = put else { return true }
                put = nil
                if let r = refuse { dev.send("ERR PUT \(r)"); return true }
                if p.data.count == p.size, CRC32.checksum(p.data) == p.crc {
                    file = p.data; puts += 1
                    dev.send("PUT OK \(p.size)")
                    dev.send(dev.hello)                 // the pad reloads and says hello again
                    dev.send("PROFILE meet MEET")
                } else {
                    dev.send("ERR PUT check failed")
                }
            default:
                return false
            }
            return true
        }
    }

    static func serialSyncTests(_ tmp: URL) async {
        check(CRC32.checksum(Data("123456789".utf8)) == 0xCBF4_3926, "CRC-32 check value")
        guard let dev = FakeDevice() else { check(false, "openpty"); return }
        defer { dev.close() }
        let fs = FakePadFS()
        dev.hello = "CUTPAD 2 test-fw 15 FS"
        dev.handler = { [unowned dev] line in fs.handle(line, dev) }
        var padDoc = ProfileStore.bundledDefault()
        padDoc.profiles[0].name = "SERIAL"
        fs.file = try? ProfileCoding.compact(padDoc)
        let defs = UserDefaults(suiteName: "cutpad-selftest-ss-\(getpid())")!
        defs.removePersistentDomain(forName: "cutpad-selftest-ss-\(getpid())")
        let store = ProfileStore(fileURL: tmp.appendingPathComponent("ss/profiles.json"))
        let link = DeviceLink(portOverride: dev.slavePath)
        let sync = DeviceSync(driveOverride: tmp.appendingPathComponent("ss/nodrive"))
        let model = AppModel(store: store, link: link, meeting: MeetingMonitor(), sync: sync,
                             bridge: MeetingBridge(port: 1), output: OutputVolumeMonitor(), defaults: defs)
        model.start(startMeetingMonitor: false, startBridge: false, startOutputMonitor: false)
        defer { link.stop() }

        check(await waitUntil(3) { link.fileTransfer && sync.reachable }, "FS hello → GET → pad copy known",
              "fs \(link.fileTransfer) state \(sync.state)")
        check(sync.viaSerial && sync.driveURL == nil && sync.locationText.contains("serial"), "sync goes over serial")
        // Unedited local default → the pad's copy (read over serial) is imported, as with a drive.
        check(await waitUntil(3) { store.doc.profiles.first?.name == "SERIAL" }, "pad copy over serial auto-imported",
              "\(model.deviceProfiles)")
        check(await waitUntil(2) { sync.state == .inSync }, "in sync after import", "\(sync.state)")

        // Edit and apply: PUT reaches the pad with the compact pad copy (enabled profiles only).
        store.doc.profiles[0].name = "APPLIED"
        if store.doc.profiles.count > 1 { store.doc.profiles[1].enabled = false }
        store.saveNow()
        check(sync.state == .differs && model.canSync, "edit → differs, can sync", "\(sync.state)")
        model.syncNow()
        check(model.lastSyncError == nil, "syncNow over serial: no error", model.lastSyncError ?? "")
        check(await waitUntil(3) { fs.puts == 1 }, "pad received one PUT")
        let want = try? ProfileCoding.compact(store.doc.padDoc)
        check(fs.file == want, "pad file == compact pad copy (disabled profile left out)")
        check(await waitUntil(3) { !sync.syncing && sync.state == .inSync && sync.reachable }, "in sync again after the pad reloads",
              "\(sync.state) syncing \(sync.syncing)")
        check(dev.lines.filter { $0 == "GET" }.count >= 2, "pad copy fetched again after its reload")
        model.syncNow()
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(fs.puts == 1, "unchanged → no second PUT (no needless pad reload)")
        check(dev.lines.contains { $0.hasPrefix("PUTD ") && $0.count <= 5 + 512 }, "PUTD lines ≤ 384 bytes of data")

        // The pad refuses: error shown, copy re-read, still differs.
        store.doc.profiles[0].name = "REFUSED"; store.saveNow()
        fs.refuse = "check failed"
        model.syncNow()
        check(await waitUntil(3) { model.lastSyncError?.contains("check failed") ?? false }, "ERR PUT → sync error shown",
              model.lastSyncError ?? "nil")
        check(await waitUntil(3) { sync.state == .differs && !sync.syncing }, "after a refused PUT the pad copy differs", "\(sync.state)")
        fs.refuse = nil

        // A pad with no profiles.json: missing, and a sync writes it.
        fs.file = nil
        link.send("HELLO")
        check(await waitUntil(3) { sync.state == .missing }, "FILE NONE → missing", "\(sync.state)")
        model.syncNow()
        check(await waitUntil(3) { fs.file == (try? ProfileCoding.compact(store.doc.padDoc)) }, "sync writes a pad with no file")

        // Old firmware (no FS) and no drive: not reachable, nothing sent.
        dev.hello = "CUTPAD 2 test-fw 15"
        link.send("HELLO")
        check(await waitUntil(3) { !link.fileTransfer && !sync.reachable && sync.state == .noDrive }, "no FS, no drive → not reachable",
              "\(sync.state)")
        check(!model.canSync, "no FS, no drive → can't sync")

        // Show drive
        link.showDrive()
        check(await waitUntil(2) { dev.lines.contains("DRIVE") }, "Show CIRCUITPY Drive sends DRIVE")
    }

    // MARK: Protocol (pty fake device)

    final class FakeDevice {
        let master: Int32
        let slavePath: String
        private var slave: Int32
        private var src: DispatchSourceRead?
        private var buf = Data()
        private let lock = NSLock()
        private var _lines: [String] = []
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return _lines }
        /// Reply to HELLO (a pad with a hidden drive adds ` FS`).
        var hello = "CUTPAD 2 test-fw 15"
        /// Extra line handling (runs on the fake device's queue); true = handled.
        var handler: ((String) -> Bool)?

        init?() {
            var m: Int32 = 0, s: Int32 = 0
            var name = [CChar](repeating: 0, count: 128)
            guard openpty(&m, &s, &name, nil, nil) == 0 else { return nil }
            var t = termios(); tcgetattr(s, &t); cfmakeraw(&t); tcsetattr(s, TCSANOW, &t)
            master = m; slave = s; slavePath = String(cString: name)
            let q = DispatchQueue(label: "fake-device")
            let r = DispatchSource.makeReadSource(fileDescriptor: m, queue: q)
            r.setEventHandler { [weak self] in self?.readMaster() }
            r.resume(); src = r
        }
        private func readMaster() {
            var chunk = [UInt8](repeating: 0, count: 1024)
            let n = read(master, &chunk, chunk.count)
            guard n > 0 else { return }
            buf.append(contentsOf: chunk[0..<n])
            while let nl = buf.firstIndex(of: 0x0A) {
                let line = String(decoding: buf[buf.startIndex..<nl], as: UTF8.self)
                buf.removeSubrange(buf.startIndex...nl)
                lock.lock(); _lines.append(line); lock.unlock()
                if let h = handler, h(line) { continue }
                if line == "HELLO" { send(hello); send("PROFILE meet MEET") }
            }
        }
        func send(_ s: String) {
            let b = Array((s + "\n").utf8)
            _ = b.withUnsafeBytes { write(master, $0.baseAddress, $0.count) }
        }
        private var closed = false
        func close() { guard !closed else { return }; closed = true; src?.cancel(); Darwin.close(master); Darwin.close(slave) }
    }

    static func waitUntil(_ timeout: TimeInterval, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return cond()
    }

    static func protocolTests(_ tmp: URL) async {
        guard let dev = FakeDevice() else { check(false, "openpty"); return }
        defer { dev.close() }
        print("        fake device at \(dev.slavePath)")
        let store = ProfileStore(fileURL: tmp.appendingPathComponent("proto/profiles.json"))
        let link = DeviceLink(portOverride: dev.slavePath)
        let model = AppModel(store: store, link: link, meeting: MeetingMonitor(),
                             sync: DeviceSync(driveOverride: tmp.appendingPathComponent("nodrive")))
        link.setFrontmost("com.example.editor")
        model.start(startMeetingMonitor: false, startOutputMonitor: false)
        defer { link.stop() }

        check(await waitUntil(3) { dev.lines.contains("HELLO") }, "host sends HELLO")
        check(await waitUntil(3) { link.connected && link.firmwareVersion == "test-fw" }, "parses CUTPAD reply",
              "connected=\(link.connected) fw=\(link.firmwareVersion ?? "nil")")
        check(await waitUntil(2) { link.currentProfileId == "meet" }, "parses PROFILE line")
        check(await waitUntil(2) { dev.lines.contains { $0 == "LABEL 0 MIC ON" || $0 == "LABEL 0 MUTED" } },
              "mic bind LABEL pushed after PROFILE", dev.lines.joined(separator: " | "))
        check(await waitUntil(2) { dev.lines.contains { $0.hasPrefix("STATE 0 ") } }, "mic bind STATE pushed")
        check(dev.lines.contains("UNPIN"), "no meeting → UNPIN sent on hello")
        check(await waitUntil(5) { dev.lines.filter { $0.hasPrefix("APP ") }.count >= 3 },
              "APP sent on connect + 2 s heartbeat", "\(dev.lines.filter { $0.hasPrefix("APP") })")

        // Clock bind: switch to a profile whose key 3 is a clock (edit locally).
        if let i = store.doc.profiles.firstIndex(where: { $0.id == "desktop" }) {
            store.doc.profiles[i].keys[3].bind = "clock"
            dev.send("PROFILE desktop DESKTOP")
            check(await waitUntil(2) { dev.lines.contains("LABEL 3 \(AppModel.clockString())") }, "clock bind LABEL pushed")
        }

        // EV → pressed keys and event stream.
        dev.send("EV KEY 2 DOWN")
        check(await waitUntil(2) { link.pressedKeys.contains(2) }, "EV KEY DOWN tracked")
        dev.send("EV KEY 2 UP"); dev.send("EV KNOB +3")
        check(await waitUntil(2) { !link.pressedKeys.contains(2) && link.knobPosition == 3 }, "EV KEY UP / KNOB turn tracked")

        // RUN host shell.
        let marker = tmp.appendingPathComponent("ran-\(UUID().uuidString)")
        let action = Action.host("shell", arg: "touch '\(marker.path)'")
        // A script action the Mac's profiles don't have is refused…
        let refusedMarker = tmp.appendingPathComponent("refused-\(UUID().uuidString)")
        dev.send("RUN \(ProfileCoding.compactAction(.host("shell", arg: "touch '\(refusedMarker.path)'")))")
        check(await waitUntil(2) { link.console.entries.contains { $0.text.contains("RUN refused") } }
              && !FileManager.default.fileExists(atPath: refusedMarker.path), "RUN refuses an unknown shell action")
        // …and runs once it is on a key.
        if let i = store.doc.profiles.firstIndex(where: { $0.id == "desktop" }) { store.doc.profiles[i].keys[5].tap = action }
        dev.send("RUN \(ProfileCoding.compactAction(action))")
        check(await waitUntil(10) { FileManager.default.fileExists(atPath: marker.path) }, "RUN host shell executes",
              model.lastRunResult ?? "")

        // Commands from the host.
        link.selectProfile("code"); link.toast("HI")
        check(await waitUntil(2) { dev.lines.contains("PROFILE code") && dev.lines.contains("TOAST HI") }, "PROFILE/TOAST sent")
        link.pin("meet"); link.unpin()
        check(await waitUntil(2) { dev.lines.contains("PIN meet") }, "PIN sent")

        // Screen: previews, Mac display sleep/lock → SLEEP/WAKE, device SLEEP 1|0.
        link.previewSaver("bounce"); link.previewBootAnimation()
        check(await waitUntil(2) { dev.lines.contains("SAVER bounce 10") && dev.lines.contains("BOOTANIM") }, "SAVER/BOOTANIM sent")
        let sleeps = { dev.lines.filter { $0 == "SLEEP" }.count }, wakes = { dev.lines.filter { $0 == "WAKE" }.count }
        link.setHostScreen(displayAsleep: true); link.setHostScreen(locked: true)
        check(await waitUntil(2) { sleeps() == 1 }, "display sleep → one SLEEP")
        link.setHostScreen(displayAsleep: false)
        try? await Task.sleep(nanoseconds: 200_000_000)
        check(wakes() == 0, "display wake while locked → no WAKE yet")
        link.setHostScreen(locked: false)
        check(await waitUntil(2) { wakes() == 1 }, "unlock → WAKE")
        dev.send("SLEEP 1")
        check(await waitUntil(2) { link.padAsleep }, "device SLEEP 1 parsed")
        dev.send("SLEEP 0")
        check(await waitUntil(2) { !link.padAsleep }, "device SLEEP 0 parsed")

        // ERR line.
        dev.send("ERR profiles.json: bad thing")
        check(await waitUntil(2) { link.lastError == "profiles.json: bad thing" }, "ERR parsed")

        // Disconnect detection: close the device side.
        dev.close()
        check(await waitUntil(3) { !link.portOpen }, "detects device gone")
    }

    // MARK: Meeting bridge (§6) with a fake extension client

    @MainActor
    final class FakeExtension {
        let task: URLSessionWebSocketTask
        private(set) var received: [[String: Any]] = []
        private(set) var closedError: Error?
        /// How to answer commands: (ok, error) or nil = never reply.
        var reply: (String) -> (Bool, String?)? = { _ in (true, nil) }
        /// Called after replying (e.g. to send the new state like the real extension).
        var afterReply: ((String) -> Void)?

        init(port: UInt16, origin: String?) {
            var r = URLRequest(url: URL(string: "ws://127.0.0.1:\(port)/bridge")!)
            if let origin { r.setValue(origin, forHTTPHeaderField: "Origin") }
            task = URLSession.shared.webSocketTask(with: r)
            task.resume()
            Task { @MainActor in await self.loop() }
        }
        private func loop() async {
            while true {
                do {
                    let m = try await task.receive()
                    guard case .string(let s) = m,
                          let o = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { continue }
                    received.append(o)
                    if o["type"] as? String == "command", let id = o["id"] as? String, let action = o["action"] as? String,
                       let (ok, err) = reply(action) {
                        await send(["type": "result", "id": id, "ok": ok, "error": err as Any? ?? NSNull()])
                        afterReply?(action)
                    }
                } catch {
                    closedError = error
                    return
                }
            }
        }
        func send(_ o: [String: Any]) async {
            guard let d = try? JSONSerialization.data(withJSONObject: o) else { return }
            try? await task.send(.string(String(decoding: d, as: UTF8.self)))
        }
        func state(tab: String, site: String = "meet", inCall: Bool = true, mic: String, cam: String, hand: String = "down") async {
            await send(["type": "state", "tab": tab, "site": site, "inCall": inCall, "mic": mic, "cam": cam,
                        "hand": hand, "title": "abc-defg-hij", "visible": true])
        }
        func commands(_ action: String) -> [[String: Any]] {
            received.filter { $0["type"] as? String == "command" && $0["action"] as? String == action }
        }
        func close() { task.cancel(with: .goingAway, reason: nil) }
    }

    static func bridgeTests(_ tmp: URL) async {
        guard let dev = FakeDevice() else { check(false, "openpty"); return }
        defer { dev.close() }
        let port = ProcessInfo.processInfo.environment["CUTPAD_BRIDGE_PORT"].flatMap { UInt16($0) }
            ?? UInt16(47700 + Int(getpid() % 200))
        let bridge = MeetingBridge(port: port, staleTimeout: 2.5, commandTimeout: 1.0, retryInterval: 1.0,
                                   identifyTimeout: 1.5)
        let store = ProfileStore(fileURL: tmp.appendingPathComponent("bridge/profiles.json"))
        let link = DeviceLink(portOverride: dev.slavePath)
        let model = AppModel(store: store, link: link, meeting: MeetingMonitor(),
                             sync: DeviceSync(driveOverride: tmp.appendingPathComponent("nodrive")), bridge: bridge,
                             output: OutputVolumeMonitor(), defaults: testDefaults)
        let meeting = model.meeting
        link.setFrontmost("com.example.editor")
        model.start(startMeetingMonitor: false, startBridge: true, startOutputMonitor: false)
        defer { link.stop(); bridge.stop() }
        func since(_ n: Int) -> [String] { Array(dev.lines.dropFirst(n)) }

        check(await waitUntil(3) { bridge.listening }, "bridge listens on 127.0.0.1:\(port)", bridge.lastError ?? "")
        check(await waitUntil(3) { link.connected && link.currentProfileId == "meet" }, "fake device connected (meet profile)")
        check(await waitUntil(2) { dev.lines.contains("LABEL 1 CAM OFF") }, "cam bind: no call, no camera → CAM OFF",
              dev.lines.joined(separator: " | "))

        // Second listener on the same port: error, no crash.
        let dup = MeetingBridge(port: port, retryInterval: 30)
        dup.start()
        check(await waitUntil(3) { dup.lastError != nil }, "port in use → error published", dup.lastError ?? "nil")
        check(!dup.listening, "duplicate bridge not listening")
        dup.stop()

        // Web pages can't connect.
        let evil = FakeExtension(port: port, origin: "https://evil.example")
        check(await waitUntil(3) { evil.closedError != nil }, "Origin https://evil.example rejected (closed)")
        let none = FakeExtension(port: port, origin: nil)
        check(await waitUntil(3) { none.closedError != nil }, "missing Origin rejected")
        check(bridge.clientCount == 0, "no clients after rejected connections", "\(bridge.clientCount)")

        let ext = FakeExtension(port: port, origin: "chrome-extension://test")
        await ext.send(["type": "hello", "version": 1, "browser": "TestBrowser"])
        check(await waitUntil(3) { bridge.clientCount == 1 && bridge.browsers == ["TestBrowser"] },
              "extension client accepted + hello", "\(bridge.clients)")
        await ext.send(["type": "ping"])
        check(await waitUntil(2) { ext.received.contains { $0["type"] as? String == "pong" } }, "ping → pong")

        // Call state: site mic off → MUTED (even though the system mic is not muted), cam on.
        var n = dev.lines.count
        await ext.state(tab: "TestBrowser:11", mic: "off", cam: "on")
        check(await waitUntil(2) { bridge.activeCall?.tab == "TestBrowser:11" }, "state → activeCall")
        check(await waitUntil(2) { since(n).contains("LABEL 0 MUTED") && since(n).contains("STATE 0 1") },
              "site mic off → LABEL 0 MUTED / STATE 0 1", since(n).joined(separator: " | "))
        check(await waitUntil(2) { since(n).contains("LABEL 1 CAM ON") && since(n).contains("STATE 1 0") },
              "cam on → LABEL 1 CAM ON", since(n).joined(separator: " | "))
        check(meeting.inMeeting && meeting.meetingViaBridge && meeting.meetingProfileId == "meet"
              && meeting.meetingHost == "meet.google.com" && meeting.siteMicMuted == true && meeting.camOn == true,
              "meeting state from bridge", "\(meeting.inMeeting) \(meeting.meetingProfileId ?? "nil")")
        check(await waitUntil(2) { since(n).contains("PIN meet") }, "bridge call pins meet immediately")

        // A newer Zoom call wins; when it goes, back to Meet.
        n = dev.lines.count
        await ext.state(tab: "TestBrowser:12", site: "zoom", mic: "on", cam: "off")
        check(await waitUntil(2) { since(n).contains("PIN zoom-web") }, "zoom call pins zoom-web", since(n).joined(separator: " | "))
        n = dev.lines.count
        await ext.send(["type": "gone", "tab": "TestBrowser:12"])
        await ext.state(tab: "TestBrowser:11", mic: "off", cam: "on")   // keep it fresh
        check(await waitUntil(2) { since(n).contains("PIN meet") }, "gone → back to meet call")

        // Site with no meetingUrls entry → settings.meetingDefault.
        let savedSettings = store.doc.settings
        store.doc.settings.meetingUrls = ["meet.google.com": "meet"]
        store.doc.settings.meetingDefault = "code"
        try? await Task.sleep(nanoseconds: 200_000_000)
        n = dev.lines.count
        await ext.state(tab: "TestBrowser:15", site: "zoom", mic: "on", cam: "on")
        check(await waitUntil(2) { since(n).contains("PIN code") }, "unmapped site → meetingDefault", since(n).joined(separator: " | "))
        await ext.send(["type": "gone", "tab": "TestBrowser:15"])
        store.doc.settings = savedSettings
        await ext.state(tab: "TestBrowser:11", mic: "off", cam: "on")
        check(await waitUntil(2) { dev.lines.last { $0.hasPrefix("PIN ") } == "PIN meet" }, "settings restored → meet")

        // mic_toggle → command to the extension; label flips optimistically, then the state confirms.
        n = dev.lines.count
        ext.reply = { _ in (true, nil) }
        ext.afterReply = { action in
            if action == "mic_toggle" { Task { await ext.state(tab: "TestBrowser:11", mic: "on", cam: "on") } }
        }
        dev.send(#"RUN {"action":"mic_toggle","type":"host"}"#)
        check(await waitUntil(2) { ext.commands("mic_toggle").first?["tab"] as? String == "TestBrowser:11" },
              "mic_toggle → bridge command to the active tab")
        check(await waitUntil(2) { since(n).contains("LABEL 0 MIC ON") && since(n).contains("STATE 0 0") },
              "mic label flips to MIC ON", since(n).joined(separator: " | "))
        check(await waitUntil(2) { since(n).contains("TOAST MIC ON") }, "toast MIC ON after toggle")
        check(await waitUntil(2) { model.lastRunResult?.hasPrefix("OK") == true }, "RUN result OK", model.lastRunResult ?? "")
        check(await waitUntil(2) { meeting.siteMicMuted == false }, "state confirms mic on")

        // Failing command: optimistic cam change is reverted, toast FAILED.
        await ext.state(tab: "TestBrowser:11", mic: "on", cam: "on")
        try? await Task.sleep(nanoseconds: 150_000_000)
        n = dev.lines.count
        ext.reply = { a in a == "cam_toggle" ? (false, "button not found") : (true, nil) }
        ext.afterReply = nil
        dev.send(#"RUN {"action":"meeting_cam","type":"host"}"#)
        check(await waitUntil(2) { since(n).contains("LABEL 1 CAM OFF") }, "meeting_cam: optimistic CAM OFF")
        check(await waitUntil(2) { since(n).contains("TOAST FAILED") }, "meeting_cam error → TOAST FAILED")
        check(await waitUntil(2) { meeting.camOn == true && since(n).last(where: { $0.hasPrefix("LABEL 1 ") }) == "LABEL 1 CAM ON" },
              "failed cam toggle reverted to CAM ON", since(n).joined(separator: " | "))

        // No reply → times out.
        await ext.state(tab: "TestBrowser:11", mic: "on", cam: "on")
        try? await Task.sleep(nanoseconds: 150_000_000)
        n = dev.lines.count
        ext.reply = { _ in nil }
        dev.send(#"RUN {"action":"meeting_hand","type":"host"}"#)
        check(await waitUntil(3) { since(n).contains("TOAST FAILED") && (model.lastRunResult ?? "").contains("no reply") },
              "unanswered command times out", model.lastRunResult ?? "")
        check(ext.commands("hand_toggle").count == 1, "meeting_hand → hand_toggle")
        ext.reply = { _ in (true, nil) }

        // Stale: no state for > staleTimeout → call ends, unpinned, cam unknown.
        n = dev.lines.count
        check(await waitUntil(4) { bridge.activeCall == nil }, "state goes stale")
        check(await waitUntil(2) { since(n).contains("UNPIN") && since(n).contains("LABEL 1 CAM OFF") },
              "stale call → UNPIN + CAM OFF (system camera)", since(n).joined(separator: " | "))
        check(!meeting.inMeeting && meeting.siteMicMuted == nil, "no meeting while extension connected but no call")

        n = dev.lines.count
        dev.send(#"RUN {"action":"meeting_leave","type":"host"}"#)
        check(await waitUntil(2) { since(n).contains("TOAST NO CALL") }, "meeting_leave without call → TOAST NO CALL")
        check(ext.commands("leave").isEmpty, "no leave command sent without a call")

        // inCall:false states don't count.
        await ext.state(tab: "TestBrowser:13", inCall: false, mic: "on", cam: "on")
        try? await Task.sleep(nanoseconds: 300_000_000)
        check(bridge.activeCall == nil, "inCall:false is not an active call")

        // Disconnect drops the client and its tabs.
        await ext.state(tab: "TestBrowser:14", mic: "on", cam: "on")
        check(await waitUntil(2) { bridge.activeCall != nil }, "new call")
        ext.close()
        check(await waitUntil(3) { bridge.clientCount == 0 && bridge.activeCall == nil }, "disconnect drops client and call")

    }

    static let testDefaults: UserDefaults = {
        let name = "cutpad-selftest-\(getpid())"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }()

    // MARK: Live state (§7): VALUE volume, speaker + camera binds

    static func liveStateTests(_ tmp: URL) async {
        guard let dev = FakeDevice() else { check(false, "openpty"); return }
        defer { dev.close() }
        let store = ProfileStore(fileURL: tmp.appendingPathComponent("live/profiles.json"))
        let link = DeviceLink(portOverride: dev.slavePath)
        let output = OutputVolumeMonitor()
        output.inject(volume: 0.42, muted: false)
        let meeting = MeetingMonitor()
        let model = AppModel(store: store, link: link, meeting: meeting,
                             sync: DeviceSync(driveOverride: tmp.appendingPathComponent("nodrive")),
                             bridge: MeetingBridge(port: 1), output: output, defaults: testDefaults)
        link.setFrontmost("com.example.editor")
        model.start(startMeetingMonitor: false, startBridge: false, startOutputMonitor: false)
        defer { link.stop() }
        func since(_ n: Int) -> [String] { Array(dev.lines.dropFirst(n)) }
        check(await waitUntil(3) { link.connected && link.currentProfileId == "meet" }, "live: device connected")

        // Camera bind without a call follows the system camera.
        check(await waitUntil(2) { dev.lines.contains("LABEL 1 CAM OFF") && dev.lines.contains("STATE 1 1") }, "cam: no camera → CAM OFF inverted")
        var n = dev.lines.count
        meeting.injectForTesting(cameraInUse: true)
        check(await waitUntil(2) { since(n).contains("LABEL 1 CAM ON") && since(n).contains("STATE 1 0") }, "cam: camera running → CAM ON",
              since(n).joined(separator: " | "))
        meeting.injectForTesting(cameraInUse: false)

        // Real CoreAudio read (read-only, never changes the volume).
        let real = OutputVolumeMonitor()
        real.start()
        let haveOutput = await waitUntil(1) { real.deviceName != nil }
        if haveOutput || ProcessInfo.processInfo.environment["CI"] == nil {
            check(haveOutput, "real output device read: \(real.deviceName ?? "none") volume \(real.volume.map { "\(Int($0 * 100))%" } ?? "n/a") muted \(real.muted)")
        } else {
            print("  SKIP  real output device read (no audio output device on CI)")
        }
        real.stop()

        let mute = store.profile(id: "desktop")?.keys.firstIndex { $0.bind == "speaker" }
        check(mute != nil, "default DESKTOP has a speaker bind")
        let ms = mute ?? 2
        n = dev.lines.count
        dev.send("PROFILE desktop DESKTOP")
        check(await waitUntil(2) { since(n).contains("VALUE 42 VOL 42%") }, "VALUE pushed after PROFILE (volume knob)", since(n).joined(separator: " | "))
        check(await waitUntil(2) { since(n).contains("LABEL \(ms) MUTE") && since(n).contains("STATE \(ms) 0") }, "speaker bind → MUTE")

        n = dev.lines.count
        output.inject(volume: 0.42, muted: true)
        check(await waitUntil(2) { since(n).contains("VALUE 42 MUTED") }, "muted → VALUE 42 MUTED", since(n).joined(separator: " | "))
        check(await waitUntil(2) { since(n).contains("LABEL \(ms) MUTED") && since(n).contains("STATE \(ms) 1") }, "speaker bind → MUTED inverted")
        output.inject(volume: 0.42, muted: false)
        try? await Task.sleep(nanoseconds: 300_000_000)

        // Spinning: 40 changes in ~0.4 s → throttled to ~10/s, final value always sent.
        n = dev.lines.count
        let spinStart = Date()
        for i in 0..<40 {
            output.inject(volume: Float(i) / 100, muted: false)
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        output.inject(volume: 0.77, muted: false)
        let spinSeconds = Date().timeIntervalSince(spinStart)
        check(await waitUntil(2) { since(n).last { $0.hasPrefix("VALUE") } == "VALUE 77 VOL 77%" }, "final VALUE after spin is sent",
              since(n).filter { $0.hasPrefix("VALUE") }.joined(separator: " | "))
        let count = since(n).filter { $0.hasPrefix("VALUE") }.count
        // ~10 lines/s while spinning (+2 for the first and final value); slow CI runners spin longer.
        let maxLines = Int(spinSeconds * 10) + 4
        check(count >= 2 && count <= maxLines && count < 41,
              "VALUE throttled while spinning (\(count) lines for 41 changes in \(String(format: "%.2f", spinSeconds)) s, max \(maxLines))")

        n = dev.lines.count
        output.inject(volume: nil, muted: false)
        check(await waitUntil(2) { since(n).contains("VALUE - NO VOL") }, "no volume control → VALUE - NO VOL")
        output.inject(volume: 0.5, muted: false)

        // A profile without a volume knob gets no VALUE.
        n = dev.lines.count
        dev.send("PROFILE figma FIGMA")
        try? await Task.sleep(nanoseconds: 400_000_000)
        check(!since(n).contains { $0.hasPrefix("VALUE") }, "no VALUE for non-volume profile", since(n).joined(separator: " | "))
        // Editing the knob of the active profile into a volume knob pushes VALUE; back → bare VALUE.
        if let i = store.doc.profiles.firstIndex(where: { $0.id == "figma" }) {
            let old = store.doc.profiles[i].knob.turn
            store.doc.profiles[i].knob.turn.left = .media("VOLUME_DECREMENT")
            store.doc.profiles[i].knob.turn.right = .media("VOLUME_INCREMENT")
            check(await waitUntil(2) { since(n).contains("VALUE 50 VOL 50%") }, "knob edited to volume → VALUE")
            store.doc.profiles[i].knob.turn = old
            check(await waitUntil(2) { since(n).contains("VALUE") }, "knob edited back → bare VALUE")
        }
    }

    // MARK: Device → app profiles (§7)

    static func deviceProfilesTests(_ tmp: URL) async {
        let drive = tmp.appendingPathComponent("dp/CIRCUITPY")
        try? FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try? "Adafruit CircuitPython 10.2.1".write(to: drive.appendingPathComponent("boot_out.txt"), atomically: true, encoding: .utf8)
        let devFile = drive.appendingPathComponent("profiles.json")
        var padDoc = ProfileStore.bundledDefault()
        padDoc.profiles[0].name = "PADX"
        try? ProfileCoding.compact(padDoc).write(to: devFile)
        let defs = UserDefaults(suiteName: "cutpad-selftest-dp-\(getpid())")!
        defs.removePersistentDomain(forName: "cutpad-selftest-dp-\(getpid())")

        guard let dev = FakeDevice() else { check(false, "openpty"); return }
        defer { dev.close() }
        let profFile = tmp.appendingPathComponent("dp/local/profiles.json")
        let store = ProfileStore(fileURL: profFile)
        let link = DeviceLink(portOverride: dev.slavePath)
        let model = AppModel(store: store, link: link, meeting: MeetingMonitor(), sync: DeviceSync(driveOverride: drive),
                             bridge: MeetingBridge(port: 1), output: OutputVolumeMonitor(), defaults: defs)
        model.start(startMeetingMonitor: false, startBridge: false, startOutputMonitor: false)
        defer { link.stop() }

        // 1. Local is the unedited default → device copy imported automatically on connect.
        check(await waitUntil(3) { store.doc.profiles.first?.name == "PADX" }, "unedited local → auto-import on connect",
              "\(model.deviceProfiles)")
        check(model.deviceProfiles == .same && link.log.contains { $0.text.contains("Imported profiles from the device") },
              "auto-import logged")

        // 2. Local edited → differs, nothing imported; Import keeps a backup.
        store.doc.profiles[0].name = "MINE"; store.saveNow()
        padDoc.profiles[0].name = "PADY"
        try? ProfileCoding.compact(padDoc).write(to: devFile)
        model.checkDeviceProfiles()
        if case .differs(let d) = model.deviceProfiles { check(d.profiles[0].name == "PADY", "edited local → differs") }
        else { check(false, "edited local → differs", "\(model.deviceProfiles)") }
        check(store.doc.profiles[0].name == "MINE", "edited local not overwritten")
        model.importDeviceProfiles()
        let backups = ((try? FileManager.default.contentsOfDirectory(atPath: profFile.deletingLastPathComponent().path)) ?? [])
            .filter { $0.hasPrefix("profiles.backup-") }
        check(store.doc.profiles[0].name == "PADY" && model.deviceProfiles == .same, "Import from device replaces local")
        if let b = backups.first, let d = try? Data(contentsOf: profFile.deletingLastPathComponent().appendingPathComponent(b)),
           let doc = try? ProfileCoding.decode(d) {
            check(doc.profiles[0].name == "MINE", "backup holds the previous profiles (\(b))")
        } else { check(false, "backup written", "\(backups)") }

        // 3. Send to device.
        store.doc.profiles[0].name = "SENT"; store.saveNow()
        model.checkDeviceProfiles()
        model.sendProfilesToDevice()
        let onPad = (try? Data(contentsOf: devFile)).flatMap { try? ProfileCoding.decode($0) }
        check(onPad?.profiles[0].name == "SENT" && model.deviceProfiles == .same, "Send to device writes the pad copy")

        // 4. Unreadable device copy is shown, not imported.
        try? Data("{not json".utf8).write(to: devFile)
        model.checkDeviceProfiles()
        if case .unreadable = model.deviceProfiles { check(store.doc.profiles[0].name == "SENT", "unreadable device copy → error, not imported") }
        else { check(false, "unreadable device copy → error", "\(model.deviceProfiles)") }

        // 5. Local default + device holding an OLDER app default → not auto-imported.
        store.restoreDefaults(); store.saveNow()
        var older = ProfileStore.bundledDefault()
        older.profiles[0].name = "OLDDEF"
        try? ProfileCoding.compact(older).write(to: devFile)
        defs.set((defs.stringArray(forKey: AppModel.seenDefaultsKey) ?? []) + [AppModel.hash(older)!], forKey: AppModel.seenDefaultsKey)
        model.checkDeviceProfiles()
        if case .differs = model.deviceProfiles { check(model.localIsDefault, "older app default on the pad → differs, not auto-imported") }
        else { check(false, "older app default on the pad → differs", "\(model.deviceProfiles)") }

        // 6. Drive mounting later triggers the check.
        try? ProfileCoding.compact(padDoc).write(to: devFile)
        let late = tmp.appendingPathComponent("dp/LATE")
        let sync2 = DeviceSync(driveOverride: late)
        let model2 = AppModel(store: ProfileStore(fileURL: tmp.appendingPathComponent("dp/local2/profiles.json")),
                              link: DeviceLink(portOverride: "/nonexistent"), meeting: MeetingMonitor(), sync: sync2,
                              bridge: MeetingBridge(port: 1), output: OutputVolumeMonitor(), defaults: defs)
        model2.start(startMeetingMonitor: false, startBridge: false, startOutputMonitor: false)
        defer { model2.link.stop() }
        try? FileManager.default.copyItem(at: drive, to: late)
        sync2.refresh(doc: model2.store.doc)
        check(await waitUntil(2) { model2.store.doc.profiles.first?.name == "PADY" }, "drive mount → device profiles checked + imported",
              "\(model2.deviceProfiles)")
    }

    // MARK: Enabled profiles + knob picker

    static func enabledProfilesTests(_ tmp: URL) {
        let dec = JSONDecoder()
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        func str<T: Encodable>(_ v: T) -> String { (try? enc.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "" }

        // Model: defaults, omit-when-default, round trip.
        let old = try? dec.decode(Profile.self, from: Data(#"{"id":"a","name":"A","keys":[]}"#.utf8))
        check(old?.enabled == true && old?.picker == "auto", "enabled: missing fields → true / auto")
        let plain = Profile.blank(id: "a", name: "A")
        check(!str(plain).contains("enabled") && !str(plain).contains("picker"), "enabled: defaults are not written", str(plain))
        var off = plain; off.enabled = false; off.picker = "never"
        check(str(off).contains(#""enabled":false"#) && str(off).contains(#""picker":"never""#), "enabled: false / picker written", str(off))
        let rt = (try? enc.encode(off)).flatMap { try? dec.decode(Profile.self, from: $0) }
        check(rt.map { $0.sameContent(as: off) } == true, "enabled: profile round-trip")
        var allOn = off; allOn.enabled = true; allOn.picker = "auto"
        check(str(allOn) == str(plain), "enabled: back to defaults writes the old bytes")
        let st = try? dec.decode(Settings.self, from: Data(#"{"brightness":0.2}"#.utf8))
        check(st?.pickerMode == "smart" && str(Settings()).contains(#""pickerMode":"smart""#), "pickerMode: default smart, always written")
        var st2 = Settings(); st2.pickerMode = "all"
        check((try? enc.encode(st2)).flatMap { try? dec.decode(Settings.self, from: $0) } == st2, "pickerMode: round-trip")
        var withApps = plain; withApps.apps = ["com.x"]
        check(plain.effectivePicker == "always" && withApps.effectivePicker == "app" && off.effectivePicker == "never",
              "picker: auto resolves by apps")

        // A small doc: a, b (off), c, d (off).
        func prof(_ id: String, _ on: Bool) -> Profile { var p = Profile.blank(id: id, name: id.uppercased()); p.enabled = on; return p }
        var doc = ProfilesDoc(profiles: [prof("a", true), prof("b", false), prof("c", true), prof("d", false)])
        doc.settings.fallbackProfile = "a"; doc.settings.meetingDefault = "a"; doc.settings.meetingUrls = [:]
        check(doc.padDoc.profiles.map(\.id) == ["a", "c"] && doc.enabledCount == 2 && doc.padDoc.settings == doc.settings,
              "padDoc: enabled profiles only, in order")
        if let c = try? ProfileCoding.compact(doc.padDoc) {
            check(!String(decoding: c, as: UTF8.self).contains("enabled"), "padDoc: compact has no enabled key")
        }

        // Validation.
        func issues(_ f: (inout ProfilesDoc) -> Void) -> [Issue] { var d = doc; f(&d); return Validator.validate(d) }
        func errs(_ f: (inout ProfilesDoc) -> Void) -> [String] { issues(f).filter { $0.severity == .error }.map(\.message) }
        func warns(_ f: (inout ProfilesDoc) -> Void) -> [String] { issues(f).filter { $0.severity == .warning }.map(\.message) }
        check(errs { _ in }.isEmpty && warns { _ in }.isEmpty, "validate: doc with disabled profiles is clean",
              (errs { _ in } + warns { _ in }).joined(separator: "; "))
        check(errs { d in for i in d.profiles.indices { d.profiles[i].enabled = false } }.contains { $0.contains("at least one") },
              "validate: no enabled profile → error")
        check(errs { $0.settings.fallbackProfile = "b" }.contains { $0.contains("fallback") && $0.contains("disabled") },
              "validate: fallback disabled → error")
        check(warns { $0.settings.meetingDefault = "b" }.contains { $0.contains("disabled") } && errs { $0.settings.meetingDefault = "b" }.isEmpty,
              "validate: meetingDefault disabled → warning")
        check(warns { $0.settings.meetingUrls = ["x.com": "d"] }.contains { $0.contains("x.com") && $0.contains("disabled") },
              "validate: meetingUrls → disabled → warning")
        check(warns { $0.profiles[0].keys[0].tap = .profile("b") }.contains { $0.contains("disabled") }, "validate: switch to disabled → warning")
        check(warns { $0.profiles[0].onEnter = .multi([.profile("d")], delayMs: nil) }.contains { $0.contains("disabled") },
              "validate: onEnter / multi to disabled → warning")
        check(warns { $0.profiles[1].keys[0].tap = .profile("d") }.isEmpty, "validate: disabled → disabled is not warned")
        check(errs { $0.profiles[0].picker = "sometimes" }.contains { $0.contains("picker") }, "validate: bad picker → error")
        check(warns { $0.profiles[0].picker = "app" }.contains { $0.contains("no apps") }, "validate: picker app without apps → warning")
        check(errs { $0.settings.pickerMode = "most" }.contains { $0.contains("pickerMode") }, "validate: bad pickerMode → error")

        // Merge on import: the pad's enabled set + the Mac's disabled ones.
        var dev = ProfilesDoc(profiles: [prof("c", true), prof("x", true), prof("d", true)])
        dev.settings = doc.settings; dev.settings.brightness = 0.5; dev.settings.fallbackProfile = "c"
        dev.profiles[0].name = "PADC"
        let m = AppModel.mergeDeviceImport(local: doc, device: dev)
        check(m.profiles.map(\.id) == ["b", "c", "x", "d"] && m.profile(id: "d")?.enabled == true && m.profile(id: "b")?.enabled == false
              && m.profile(id: "c")?.name == "PADC" && m.settings == dev.settings,
              "merge: pad profiles + disabled kept, pad wins an id clash", m.profiles.map { "\($0.id)\($0.enabled ? "" : "-off")" }.joined(separator: ","))
        check(AppModel.samePadContent(m, dev), "merge: result's pad copy equals the pad's")
        var devStray = dev; devStray.profiles.append(prof("zz", false))
        check(AppModel.mergeDeviceImport(local: doc, device: devStray).profile(id: "zz") == nil, "merge: a disabled profile in the pad file is dropped")
        var local2 = doc; local2.profiles.insert(prof("first-off", false), at: 0)
        check(AppModel.mergeDeviceImport(local: local2, device: dev).profiles.first?.id == "first-off", "merge: leading disabled profile stays first")

        // Sync writes and compares only the pad copy.
        let drive = tmp.appendingPathComponent("en/CIRCUITPY")
        try? FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try? "Adafruit CircuitPython 10.2.1".write(to: drive.appendingPathComponent("boot_out.txt"), atomically: true, encoding: .utf8)
        let devFile = drive.appendingPathComponent(DeviceSync.fileName)
        let sync = DeviceSync(driveOverride: drive)
        do {
            try sync.sync(doc: doc)
            let onPad = try ProfileCoding.decode(Data(contentsOf: devFile))
            check(onPad.profiles.map(\.id) == ["a", "c"] && sync.state == .inSync, "sync: pad gets enabled profiles only", "\(onPad.profiles.map(\.id))")
            var d2 = doc; d2.profiles[3].keys[0].label = "CHG"
            sync.refresh(doc: d2)
            check(sync.state == .inSync, "sync: editing a disabled profile keeps the pad in sync")
            d2.profiles[2].enabled = false
            sync.refresh(doc: d2)
            check(sync.state == .differs, "sync: disabling a profile → pad differs")
            d2 = doc; d2.profiles[1].enabled = true
            sync.refresh(doc: d2)
            check(sync.state == .differs, "sync: enabling a profile → pad differs")
            var full = doc; full.profiles[1].enabled = false
            try ProfileCoding.compact(full).write(to: devFile)       // a pad file still holding disabled profiles
            sync.refresh(doc: doc)
            check(sync.state == .inSync, "sync: disabled profiles in the pad file are ignored")
        } catch { check(false, "sync with disabled profiles", "\(error)") }

        // AppModel: conflict detection and Import from Pad keep the Mac's disabled profiles.
        let suite = "cutpad-selftest-en-\(getpid())"
        let defs = UserDefaults(suiteName: suite)!
        defs.removePersistentDomain(forName: suite)
        defer { defs.removePersistentDomain(forName: suite) }
        let store = ProfileStore(fileURL: tmp.appendingPathComponent("en/local/profiles.json"))
        store.doc = doc; store.saveNow()
        let model = AppModel(store: store, link: DeviceLink(portOverride: "/nonexistent"), meeting: MeetingMonitor(),
                             sync: sync, bridge: MeetingBridge(port: 1), output: OutputVolumeMonitor(), defaults: defs)
        try? ProfileCoding.compact(doc.padDoc).write(to: devFile)
        model.checkDeviceProfiles()
        check(model.deviceProfiles == .same, "device: pad without the disabled profiles is not a conflict", "\(model.deviceProfiles)")
        try? ProfileCoding.compact(dev).write(to: devFile)
        model.checkDeviceProfiles()
        if case .differs = model.deviceProfiles { check(store.doc.profiles.count == 4, "device: different pad → differs, nothing imported") }
        else { check(false, "device: different pad → differs", "\(model.deviceProfiles)") }
        model.importDeviceProfiles()
        check(store.doc.profiles.map(\.id) == ["b", "c", "x", "d"] && store.profile(id: "b")?.enabled == false
              && model.deviceProfiles == .same && sync.state == .inSync,
              "device: Import from Pad keeps disabled profiles", "\(store.doc.profiles.map(\.id)) \(model.deviceProfiles) \(sync.state)")
        let reread = (try? Data(contentsOf: store.fileURL)).flatMap { try? ProfileCoding.decode($0) }
        check(reread?.profile(id: "b")?.enabled == false, "device: disabled profile saved after import")
    }

    // MARK: Library (presets + LabelSuggest)

    static func libraryTests() {
        func ok(_ s: String, _ max: Int) -> Bool {
            s.count <= max && s.unicodeScalars.allSatisfy { $0.value >= 0x20 && $0.value < 0x7F } && s == s.uppercased()
        }
        let cases: [(Action, String)] = [
            (.keys(["CMD", "Z"]), "UNDO"), (.keys(["CMD", "C"]), "COPY"), (.keys(["SPACE"]), "PLAY"),
            (.keys(["GUI", "S"]), "SAVE"), (.keys(["CMD", "K"]), "CMD+K"), (.media("SCAN_NEXT_TRACK"), "NEXT"),
            (.text("continue now"), "CONTIN"), (.host("open_url", arg: "https://www.youtube.com/watch"), "YOUTUB"),
            (.host("open_url", arg: "https://claude.ai/new"), "CLAUDE"), (.host("open_url", arg: "https://"), "WEB"), (.host("meeting_cam", arg: nil), "CAM"),
        ]
        let got = cases.map { LabelSuggest.label(for: $0.0) }
        check(got == cases.map(\.1), "LabelSuggest labels", zip(got, cases.map(\.1)).filter { $0 != $1 }.map { "\($0)≠\($1)" }.joined(separator: " "))
        check(LabelSuggest.appLabel("Visual Studio Code") == "VSCODE" && LabelSuggest.appLabel("DaVinci Resolve") == "RESOLV",
              "LabelSuggest app names", "\(LabelSuggest.appLabel("Visual Studio Code")) \(LabelSuggest.appLabel("DaVinci Resolve"))")
        let all: [Action] = [.keys(["CTRL", "OPT", "SHIFT", "CMD", "PAGE_DOWN"]), .text("Ünïcödé “quotes” and a long sentence"),
                             .host("shortcut", arg: "Toggle Do Not Disturb"), .multi([], delayMs: nil), .shuttle(-1), .profile("next")]
        check(all.allSatisfy { ok(LabelSuggest.label(for: $0), 6) && ok(LabelSuggest.toast(for: $0), 10) },
              "LabelSuggest output is ≤6/≤10 uppercase ASCII", all.map { LabelSuggest.label(for: $0) + "/" + LabelSuggest.toast(for: $0) }.joined(separator: " "))

        let lib = PresetLibrary.build()
        let ids = lib.keys.map(\.id)
        check(Set(ids).count == ids.count, "preset ids unique (\(lib.keys.count) keys, \(lib.knobs.count) knobs, \(lib.templates.count) templates)")
        let bad = lib.keys.filter { !ok($0.key.label, 6) || !ok($0.key.toast, 10) || !PresetCategory.all.contains($0.category)
            || ($0.key.hold.map { $0.name.count > Limits.holdName } ?? false) }
        check(bad.isEmpty, "presets: label ≤6, toast ≤10, ASCII, known category", bad.map(\.id).joined(separator: " "))
        let symbols = Set(lib.keys.map(\.symbol) + lib.knobs.map(\.symbol) + lib.templates.map(\.symbol))
        let missing = symbols.filter { NSImage(systemSymbolName: $0, accessibilityDescription: nil) == nil }
        check(missing.isEmpty, "preset SF Symbols exist", missing.sorted().joined(separator: " "))
        var doc = ProfilesDoc()
        doc.settings.fallbackProfile = "t0"; doc.settings.meetingDefault = "t0"; doc.settings.meetingUrls = [:]
        for (i, t) in lib.templates.enumerated() {
            var p = Profile(id: "t\(i)", name: "T\(i)"); p.keys = t.keys; p.knob = t.knob; doc.profiles.append(p)
        }
        let errs = Validator.validate(doc).filter { $0.severity == .error }
        check(lib.templates.allSatisfy { $0.keys.count == 6 } && errs.isEmpty, "templates validate", errs.map(\.message).joined(separator: "; "))
        check(PresetLibrary.dynamicKeyPreset(id: "app:com.apple.finder")?.key.tap == .host("open_app", arg: "com.apple.finder"),
              "dynamic app: preset")
    }
}

