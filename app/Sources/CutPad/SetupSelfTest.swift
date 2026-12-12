// Self-tests for the setup work: import/export, reset to default, the auto-sync state
// machine; plus offscreen renders of the Setup window, menu and Settings tabs
// (CUTPAD_SETUP_RENDER_DIR=<dir>). Never touches the real pad or CIRCUITPY.
import AppKit
import CutPadSystem
import Foundation
import SwiftUI

extension SelfTest {
    static func setupTests(_ tmp: URL) async {
        transferTests(tmp)
        resetTests(tmp)
        await autoSyncTests(tmp)
        if let dir = ProcessInfo.processInfo.environment["CUTPAD_SETUP_RENDER_DIR"] {
            await renderSetup(to: URL(fileURLWithPath: dir), tmp: tmp)
        }
    }

    // MARK: Import / export

    static func transferTests(_ tmp: URL) {
        let store = ProfileStore(fileURL: tmp.appendingPathComponent("transfer/a/profiles.json"))
        guard store.doc.profiles.count >= 3 else { check(false, "transfer: default has ≥3 profiles"); return }
        // Make profile 0 switch to profile 1, so the export carries an internal reference.
        let p0 = store.doc.profiles[0], p1 = store.doc.profiles[1]
        store.doc.profiles[0].keys[5].tap = .profile(p1.id)
        let data = store.exportData(profileUIDs: [p1.uid, store.doc.profiles[0].uid])
        let decoded = try? ProfileCoding.decode(data)
        check(decoded?.profiles.map(\.id) == [p0.id, p1.id], "export: only the chosen profiles, in sidebar order",
              "\(decoded?.profiles.map(\.id) ?? [])")
        check(String(decoding: data, as: UTF8.self).contains("\n  "), "export: pretty-printed")

        // Round trip into a store that doesn't have them: same ids, same content.
        let other = ProfileStore(fileURL: tmp.appendingPathComponent("transfer/b/profiles.json"))
        other.doc.profiles.removeAll { $0.id == p0.id || $0.id == p1.id }
        other.doc.settings.fallbackProfile = other.doc.profiles[0].id
        other.doc.settings.meetingDefault = other.doc.profiles[0].id
        let before = other.doc.profiles.count
        do {
            let uids = try other.importData(data)
            let got = uids.compactMap { u in other.doc.profiles.first { $0.uid == u } }
            check(got.count == 2 && other.doc.profiles.count == before + 2, "import: adds the profiles and returns their uids")
            check(got.map(\.id) == [p0.id, p1.id] && got[0].sameContent(as: store.doc.profiles[0]) && got[1].sameContent(as: p1),
                  "import/export round trip keeps ids and content")
        } catch { check(false, "import round trip", "\(error)") }

        // Import into the original store: every id and name clashes.
        do {
            let n = store.doc.profiles.count
            let uids = try store.importData(data)
            let got = uids.compactMap { u in store.doc.profiles.first { $0.uid == u } }
            check(got.map(\.id) == ["\(p0.id)-2", "\(p1.id)-2"], "import: clashing ids renamed id-2", "\(got.map(\.id))")
            check(got.map(\.name) == [ProfileStore.uniqueName(p0.name, taken: [p0.name.uppercased()]),
                                      ProfileStore.uniqueName(p1.name, taken: [p1.name.uppercased()])]
                  && got.allSatisfy { $0.name.count <= Limits.profileName } && got[0].name.hasSuffix(" 2"),
                  "import: clashing names get a number", "\(got.map(\.name))")
            check(got[0].keys[5].tap == .profile("\(p1.id)-2"), "import: switch between imported profiles follows the rename")
            check(store.doc.profiles.count == n + 2 && !store.hasErrors, "import: store still valid", "\(store.errors.map(\.message))")
            let again = try store.importData(data)
            let ids3 = again.compactMap { u in store.doc.profiles.first { $0.uid == u }?.id }
            check(ids3 == ["\(p0.id)-3", "\(p1.id)-3"], "import twice → id-3", "\(ids3)")
        } catch { check(false, "import with clashes", "\(error)") }

        // Bad files.
        let count = store.doc.profiles.count
        check((try? store.importData(Data("hello".utf8))) == nil && store.doc.profiles.count == count, "import: not JSON → error, nothing added")
        do { _ = try store.importData(Data(#"{"version":1,"profiles":[]}"#.utf8)); check(false, "import: empty → error") }
        catch { check((error as? ProfileTransferError) == .empty, "import: empty file → error") }
        var broken = ProfilesDoc(profiles: [Profile.blank(id: "x", name: "X")])
        broken.profiles[0].keys[0].label = "TOOLONGLABEL"   // (a short key list is padded on load, so not that)
        do { _ = try store.importData(try ProfileCoding.pretty(broken)); check(false, "import: invalid profile → error") }
        catch {
            if case .invalid? = error as? ProfileTransferError { check(store.doc.profiles.count == count, "import: invalid profile rejected") }
            else { check(false, "import: invalid profile rejected", "\(error)") }
        }
        let long = String(repeating: "a", count: 24)
        let u = ProfileStore.uniqueId(base: long, taken: [long])
        check(u.count <= 24 && u.hasSuffix("-2") && Validator.isValidId(u), "uniqueId stays within 24 chars (\(u))")
        check(ProfileStore.uniqueId(base: "My App!", taken: []) == "my-app", "uniqueId sanitises")
    }

    // MARK: Reset to default

    static func resetTests(_ tmp: URL) {
        let store = ProfileStore(fileURL: tmp.appendingPathComponent("reset/profiles.json"))
        let p = store.doc.profiles[0]
        store.doc.profiles[0].name = "CHANGED"
        store.doc.profiles[0].keys[0].label = "X"
        check(store.differsFromDefault(p.uid) == true, "differsFromDefault after edit")
        check(store.resetToDefault(p.uid), "resetToDefault returns true for a bundled profile")
        check(store.doc.profiles[0].uid == p.uid && store.doc.profiles[0].sameContent(as: p), "resetToDefault restores content, keeps uid")
        check(store.differsFromDefault(p.uid) == false, "differsFromDefault false after reset")
        let n = store.addProfile()
        check(!store.resetToDefault(n.uid) && !store.hasDefault(n.uid), "resetToDefault false for a profile with no default")
    }

    // MARK: Auto-sync

    static func autoSyncTests(_ tmp: URL) async {
        // Default off; an explicit choice is kept.
        let suite = "cutpad-selftest-as-\(getpid())"
        let defs = UserDefaults(suiteName: suite)!
        defs.removePersistentDomain(forName: suite)
        let suiteOff = suite + "-off"
        let defsOff = UserDefaults(suiteName: suiteOff)!
        defsOff.removePersistentDomain(forName: suiteOff)
        defsOff.set(false, forKey: AppModel.autoSyncKey)
        defer { defs.removePersistentDomain(forName: suite); defsOff.removePersistentDomain(forName: suiteOff) }
        let suiteNew = suite + "-new"
        let defsNew = UserDefaults(suiteName: suiteNew)!
        defsNew.removePersistentDomain(forName: suiteNew)
        defer { defsNew.removePersistentDomain(forName: suiteNew) }
        let fresh = AppModel(store: ProfileStore(fileURL: tmp.appendingPathComponent("as/new/profiles.json")),
                             link: DeviceLink(portOverride: "/nonexistent"), meeting: MeetingMonitor(),
                             sync: DeviceSync(driveOverride: tmp.appendingPathComponent("as/nodrive")),
                             bridge: MeetingBridge(port: 1), output: OutputVolumeMonitor(), defaults: defsNew)
        check(!fresh.autoSync, "auto-sync: off by default (changes wait for Apply to Pad)")
        defs.set(true, forKey: AppModel.autoSyncKey)   // the rest of these tests exercise auto-sync on

        let off = AppModel(store: ProfileStore(fileURL: tmp.appendingPathComponent("as/off/profiles.json")),
                           link: DeviceLink(portOverride: "/nonexistent"), meeting: MeetingMonitor(),
                           sync: DeviceSync(driveOverride: tmp.appendingPathComponent("as/nodrive")),
                           bridge: MeetingBridge(port: 1), output: OutputVolumeMonitor(), defaults: defsOff)
        check(!off.autoSync, "auto-sync: explicit off is kept")

        let drive = tmp.appendingPathComponent("as/CIRCUITPY")       // not there yet
        let devFile = drive.appendingPathComponent("profiles.json")
        let store = ProfileStore(fileURL: tmp.appendingPathComponent("as/local/profiles.json"))
        let sync = DeviceSync(driveOverride: drive)
        let model = AppModel(store: store, link: DeviceLink(portOverride: "/nonexistent"), meeting: MeetingMonitor(),
                             sync: sync, bridge: MeetingBridge(port: 1), output: OutputVolumeMonitor(), defaults: defs)
        model.autoSyncDelay = 0.3
        model.start(startMeetingMonitor: false, startBridge: false, startOutputMonitor: false)
        defer { model.link.stop() }
        check(model.autoSync, "auto-sync: explicit on is kept")
        check(model.syncStatus == .noPad(padOnline: false), "auto-sync: no pad, nothing pending → Pad not connected", "\(model.syncStatus)")

        // Edit with the pad away → waits for it.
        store.doc.profiles[0].keys[0].label = "AWAY"
        check(await waitUntil(3) { model.syncStatus == .waitingForPad(padOnline: false) && model.pendingSync },
              "auto-sync: edit without pad → pending, “will sync when it's plugged in”", "\(model.syncStatus)")
        check(model.syncStatus.title == "Pad not connected; will sync when it's plugged in", "auto-sync: waiting wording")

        // Pad's drive appears → pending edits are written.
        try? FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try? "Adafruit CircuitPython 10.2.1".write(to: drive.appendingPathComponent("boot_out.txt"), atomically: true, encoding: .utf8)
        model.refreshSync()      // what the volume-mount notification does
        func padDoc() -> ProfilesDoc? { (try? Data(contentsOf: devFile)).flatMap { try? ProfileCoding.decode($0) } }
        check(await waitUntil(3) { padDoc()?.profiles[0].keys[0].label == "AWAY" }, "auto-sync: drive appears → pending edits synced")
        check(await waitUntil(2) { model.syncStatus == .synced && !model.pendingSync }, "auto-sync: → Synced to pad", "\(model.syncStatus)")

        // Edit → Syncing… → written after the debounce → Synced.
        store.doc.profiles[0].keys[0].label = "NEXT"
        check(await waitUntil(1) { model.syncStatus == .syncing }, "auto-sync: edit → Syncing…", "\(model.syncStatus)")
        check(padDoc()?.profiles[0].keys[0].label == "AWAY", "auto-sync: not written before the debounce")
        check(await waitUntil(4) { padDoc()?.profiles[0].keys[0].label == "NEXT" && model.syncStatus == .synced },
              "auto-sync: pending → synced after the debounce", "\(model.syncStatus)")

        // Rapid edits → one write with the last value.
        let mtime0 = (try? FileManager.default.attributesOfItem(atPath: devFile.path)[.modificationDate] as? Date) ?? nil
        for i in 0..<5 { store.doc.profiles[0].keys[1].label = "R\(i)"; try? await Task.sleep(nanoseconds: 50_000_000) }
        check(await waitUntil(4) { padDoc()?.profiles[0].keys[1].label == "R4" && model.syncStatus == .synced },
              "auto-sync: burst of edits → last value synced")
        let mtime1 = (try? FileManager.default.attributesOfItem(atPath: devFile.path)[.modificationDate] as? Date) ?? nil
        check(mtime1 != mtime0, "auto-sync: pad file rewritten for the burst")

        // Validation error blocks sync and says why.
        store.doc.profiles[0].keys[0].label = "TOOLONGLABEL"
        check(await waitUntil(3) { model.syncStatus == .blocked(1) }, "auto-sync: error → “Fix 1 problem to sync”", "\(model.syncStatus)")
        try? await Task.sleep(nanoseconds: 700_000_000)
        check(padDoc()?.profiles[0].keys[0].label == "NEXT" && model.syncStatus.title == "Fix 1 problem to sync",
              "auto-sync: errors are never synced")
        store.doc.profiles[0].keys[0].label = "FIXED"
        check(await waitUntil(4) { padDoc()?.profiles[0].keys[0].label == "FIXED" && model.syncStatus == .synced },
              "auto-sync: fixing the error syncs", "\(model.syncStatus)")

        // Auto-sync off: edits wait for Sync Now.
        model.autoSync = false
        store.doc.profiles[0].keys[0].label = "MANUAL"
        check(await waitUntil(3) { model.syncStatus == .notSynced }, "auto-sync off: edit → Not synced", "\(model.syncStatus)")
        check(padDoc()?.profiles[0].keys[0].label == "FIXED", "auto-sync off: pad untouched")
        model.autoSync = true
        check(await waitUntil(3) { padDoc()?.profiles[0].keys[0].label == "MANUAL" && model.syncStatus == .synced },
              "auto-sync turned back on → pending edits synced")

        // Pad changed elsewhere (another Mac) and nothing pending here → conflict, no overwrite.
        var foreign = store.doc
        foreign.profiles[0].keys[0].label = "OTHER"
        try? ProfileCoding.compact(foreign).write(to: devFile)
        model.padAppeared()
        check(model.syncStatus == .conflict && padDoc()?.profiles[0].keys[0].label == "OTHER",
              "auto-sync: pad changed elsewhere → asks (conflict), doesn't overwrite", "\(model.syncStatus)")
        store.doc.profiles[0].keys[2].label = "EDIT"
        try? await Task.sleep(nanoseconds: 800_000_000)
        check(padDoc()?.profiles[0].keys[0].label == "OTHER", "auto-sync: conflict blocks auto-sync")
        model.sendProfilesToDevice()
        check(model.syncStatus == .synced && padDoc()?.profiles[0].keys[2].label == "EDIT", "auto-sync: Send to Pad resolves the conflict",
              "\(model.syncStatus)")

        // Drive goes away, edits wait, persisted pending flag survives a new model.
        try? FileManager.default.removeItem(at: drive)
        model.refreshSync()
        store.doc.profiles[0].keys[0].label = "LATER"
        check(await waitUntil(3) { model.syncStatus == .waitingForPad(padOnline: false) }, "auto-sync: drive removed → waiting again")
        store.saveNow()
        let model2 = AppModel(store: ProfileStore(fileURL: store.fileURL), link: DeviceLink(portOverride: "/nonexistent"),
                              meeting: MeetingMonitor(), sync: DeviceSync(driveOverride: drive), bridge: MeetingBridge(port: 1),
                              output: OutputVolumeMonitor(), defaults: defs)
        check(model2.pendingSync && model2.syncStatus == .waitingForPad(padOnline: false), "auto-sync: pending survives a relaunch")
    }

    // MARK: Rendering (dev aid)

    static func renderSetup(to dir: URL, tmp: URL) async {
        _ = NSApplication.shared
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let dev = FakeDevice() else { return }
        defer { dev.close() }
        let drive = tmp.appendingPathComponent("render/CIRCUITPY")
        try? FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try? "Adafruit CircuitPython 10.2.1".write(to: drive.appendingPathComponent("boot_out.txt"), atomically: true, encoding: .utf8)
        let suite = "cutpad-selftest-render-\(getpid())"
        let defs = UserDefaults(suiteName: suite)!
        defer { defs.removePersistentDomain(forName: suite) }
        let model = AppModel(store: ProfileStore(fileURL: tmp.appendingPathComponent("render/profiles.json")),
                             link: DeviceLink(portOverride: dev.slavePath), meeting: MeetingMonitor(),
                             sync: DeviceSync(driveOverride: drive), bridge: MeetingBridge(port: 1),
                             output: OutputVolumeMonitor(), defaults: defs)
        model.autoSyncDelay = 0.1
        model.start(startMeetingMonitor: false, startBridge: false, startOutputMonitor: false)
        defer { model.link.stop() }
        _ = await waitUntil(3) { model.link.connected && model.syncStatus == .synced }

        let checks = SetupChecks()
        checks.refresh()
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        snapshot(OnboardingView(checks: checks, startChecks: false).environmentObjects(model),
                 size: NSSize(width: 600, height: 760), to: dir.appendingPathComponent("setup-window.png"))

        // A menu-like rendering of the menu bar content (the real one is an NSMenu).
        let menu = VStack(alignment: .leading, spacing: 6) { MenuBarContent() }
            .buttonStyle(.borderless)
            .padding(12)
            .frame(width: 320, alignment: .leading)
            .environmentObjects(model)
        snapshot(menu, size: NSSize(width: 320, height: 380), to: dir.appendingPathComponent("menu-bar.png"))

        // Validation problem → blocked status in the menu.
        model.store.doc.profiles[0].keys[0].label = "TOOLONGLABEL"
        _ = await waitUntil(2) { model.syncStatus == .blocked(1) }
        snapshot(menu, size: NSSize(width: 320, height: 380), to: dir.appendingPathComponent("menu-bar-blocked.png"))
        model.store.doc.profiles[0].keys[0].label = "OK"
        _ = await waitUntil(3) { model.syncStatus == .synced }

        // Every settings page as the app shows it: inside the main window, opened the way the
        // "Settings…" items do (EditorNav), with the app's real environment objects. A page that
        // reads an @EnvironmentObject MainWindow doesn't provide crashes here.
        for page in SettingsPage.allCases {
            EditorNav.shared.request = .init(profileID: "", slot: nil, settings: page)
            let url = dir.appendingPathComponent("settings-\(page.rawValue).png")
            try? FileManager.default.removeItem(at: url)
            snapshot(MainWindow().environmentObjects(model), size: NSSize(width: 1100, height: 760), to: url)
            check(FileManager.default.fileExists(atPath: url.path), "settings page \(page.rawValue) renders in the main window")
        }
        print("        rendered setup/menu/settings to \(dir.path)")
    }

    /// Draws a view in an offscreen window (real AppKit controls, unlike ImageRenderer).
    static func snapshot<V: View>(_ view: V, size: NSSize, to url: URL) {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -10000, y: -10000), size: size),
                         styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = host
        w.backgroundColor = .windowBackgroundColor
        w.orderFrontRegardless()
        for _ in 0..<8 { RunLoop.main.run(until: Date().addingTimeInterval(0.1)); host.layoutSubtreeIfNeeded(); host.display() }
        // CALayer.render captures SwiftUI text, which cacheDisplay(in:to:) misses offscreen.
        let scale: CGFloat = 2
        if let layer = host.layer ?? w.contentView?.layer,
           let ctx = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8,
                               bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue) {
            ctx.setFillColor(NSColor.windowBackgroundColor.usingColorSpace(.sRGB)?.cgColor ?? .white)
            ctx.fill(CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale))
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: 0, y: size.height); ctx.scaleBy(x: 1, y: -1)   // the hosting layer draws top-down
            layer.render(in: ctx)
            if let img = ctx.makeImage() {
                try? NSBitmapImageRep(cgImage: img).representation(using: .png, properties: [:])?.write(to: url)
            }
        } else if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        w.orderOut(nil)
        w.close()
    }
}
