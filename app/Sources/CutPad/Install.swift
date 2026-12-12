// Install-time helpers that run once at launch (owned by packaging; see app/packaging/).
//
//   1. "Move to Applications": when CutPad is started straight from the DMG (read-only
//      volume) or from a Gatekeeper-translocated copy, offer to copy it into /Applications
//      (or ~/Applications if /Applications isn't writable) and relaunch from there.
//   2. Launch at login: the first time CutPad runs from an Applications folder it registers
//      itself as a login item (SMAppService.mainApp), once. The flag lives in UserDefaults,
//      so turning it off in Settings later sticks.
//   3. `CutPad --unregister-login-item` unregisters the login item and exits (used by
//      packaging/uninstall.sh; SMAppService.mainApp can only be changed by the app itself).
//
// Wiring (AppDelegate.applicationDidFinishLaunching, before model.start()):
//     if Install.handleLaunch() { return }
import AppKit
import ServiceManagement

@MainActor
enum Install {
    static let autoLoginKey = "install.didAutoRegisterLoginItem"

    /// Runs the launch-time install checks. Returns true when this instance is about to quit
    /// because a relocated copy is being launched; the caller should then skip its startup.
    @discardableResult
    static func handleLaunch(defaults: UserDefaults = .standard) -> Bool {
        if CommandLine.arguments.contains("--unregister-login-item") {
            try? SMAppService.mainApp.unregister()
            exit(SMAppService.mainApp.status == .enabled ? 1 : 0)
        }
        let bundle = Bundle.main.bundleURL
        // `swift run` / raw executables: nothing to install.
        guard bundle.pathExtension == "app" else { return false }
        if needsMove(bundle), offerMove(bundle) { return true }
        registerLoginItemOnce(bundle, defaults: defaults)
        return false
    }

    // MARK: Location

    static func isInApplicationsFolder(_ url: URL) -> Bool {
        let parent = url.deletingLastPathComponent().standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").standardizedFileURL.path
        return parent == "/Applications" || parent == home || parent.hasPrefix("/Applications/") || parent.hasPrefix(home + "/")
    }

    static func isTranslocated(_ url: URL) -> Bool { url.path.contains("/AppTranslocation/") }

    static func isOnReadOnlyVolume(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false
    }

    /// Only DMG / translocated launches are nagged; a dev build in app/build/ is left alone.
    static func needsMove(_ url: URL) -> Bool {
        !isInApplicationsFolder(url) && (isTranslocated(url) || isOnReadOnlyVolume(url))
    }

    static func installDestination() -> URL {
        let fm = FileManager.default
        if fm.isWritableFile(atPath: "/Applications") { return URL(fileURLWithPath: "/Applications/CutPad.app") }
        let home = fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications")
        try? fm.createDirectory(at: home, withIntermediateDirectories: true)
        return home.appendingPathComponent("CutPad.app")
    }

    // MARK: Move to Applications

    /// Asks, copies, launches the copy and quits. Returns true if this instance is quitting.
    private static func offerMove(_ src: URL) -> Bool {
        let dest = installDestination()
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move CutPad to your Applications folder?"
        alert.informativeText = "CutPad is running from \(isTranslocated(src) ? "a temporary location" : "the disk image"). "
            + "Install it in \(dest.deletingLastPathComponent().path) so it can launch at login and keep its permissions."
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        let fm = FileManager.default
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "com.cutpad.app")
            .filter { $0.processIdentifier != getpid() }
        do {
            if !others.isEmpty {
                others.forEach { $0.terminate() }
                // Give the installed copy a moment to release the pad's serial port.
                let deadline = Date().addingTimeInterval(5)
                while others.contains(where: { !$0.isTerminated }) && Date() < deadline {
                    RunLoop.current.run(until: Date().addingTimeInterval(0.1))
                }
            }
            let tmp = dest.deletingLastPathComponent().appendingPathComponent(".CutPad.app.installing")
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: src, to: tmp)
            if fm.fileExists(atPath: dest.path) {
                _ = try fm.replaceItemAt(dest, withItemAt: tmp)
            } else {
                try fm.moveItem(at: tmp, to: dest)
            }
        } catch {
            let e = NSAlert(error: error)
            e.messageText = "Couldn't move CutPad to \(dest.deletingLastPathComponent().path)"
            e.runModal()
            return false
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: dest, configuration: cfg) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
        return true
    }

    // MARK: Launch at login

    /// Registers the login item once, for an installed copy only. Never re-enables it after
    /// the user turns it off (the flag is set even if registration needs approval or fails).
    private static func registerLoginItemOnce(_ bundle: URL, defaults: UserDefaults) {
        guard isInApplicationsFolder(bundle), !defaults.bool(forKey: autoLoginKey) else { return }
        defaults.set(true, forKey: autoLoginKey)
        guard SMAppService.mainApp.status != .enabled else { return }
        do { try SMAppService.mainApp.register() } catch {
            if ProcessInfo.processInfo.environment["CUTPAD_DEBUG"] != nil {
                try? FileHandle.standardError.write(contentsOf: Data("login item: \(error.localizedDescription)\n".utf8))
            }
        }
    }
}
