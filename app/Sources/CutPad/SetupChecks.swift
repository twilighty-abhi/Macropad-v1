// Checks for the Setup window that the rest of the app doesn't already publish: Dia
// Automation permission, Dia's profiles, Screen Recording, launch at login. Created when
// the Setup window opens and released when it closes; it re-checks only on open, on
// "Check Again" and when CutPad becomes active again (e.g. back from System Settings).
// No timers, no polling.
import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ServiceManagement

@MainActor
final class SetupChecks: ObservableObject {
    static let diaBundleID = "company.thebrowser.dia"

    enum Automation: Equatable {
        case checking
        case notInstalled      // Dia isn't on this Mac: nothing to allow
        case notRunning        // can't tell until Dia is open
        case granted
        case notDetermined     // macOS hasn't asked yet
        case denied
        case failed(String)
    }

    @Published private(set) var automation: Automation = .checking
    /// Dia profile names (from AppleScript; empty until Automation is allowed and Dia runs).
    @Published private(set) var diaProfiles: [String] = []
    @Published private(set) var screenRecording = CGPreflightScreenCaptureAccess()
    @Published private(set) var loginItem: SMAppService.Status = SMAppService.mainApp.status
    @Published var lastActionError: String?

    private var activeObserver: NSObjectProtocol?
    private var checkTask: Task<Void, Never>?

    var diaInstalled: Bool { NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.diaBundleID) != nil }
    var diaRunning: Bool { !NSRunningApplication.runningApplications(withBundleIdentifier: Self.diaBundleID).isEmpty }

    /// Call when the window appears; `stop()` when it goes away.
    func start() {
        refresh()
        guard activeObserver == nil else { return }
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    func stop() {
        if let o = activeObserver { NotificationCenter.default.removeObserver(o) }
        activeObserver = nil
        checkTask?.cancel(); checkTask = nil
    }

    func refresh() {
        let sr = CGPreflightScreenCaptureAccess()
        if sr != screenRecording { screenRecording = sr }
        let li = SMAppService.mainApp.status
        if li != loginItem { loginItem = li }
        checkAutomation(prompt: false)
    }

    // MARK: Automation (Dia)

    /// Without `prompt`, asks TCC quietly (never shows a dialog, never launches Dia).
    /// With `prompt`, runs a harmless `count windows` so macOS shows its Allow dialog once.
    func checkAutomation(prompt: Bool) {
        guard diaInstalled else { automation = .notInstalled; diaProfiles = []; return }
        guard diaRunning else { automation = .notRunning; diaProfiles = []; return }
        checkTask?.cancel()
        if automation != .granted { automation = .checking }
        checkTask = Task { [weak self] in
            let status: Automation
            if prompt {
                let r = await Self.osascript("tell application id \"\(Self.diaBundleID)\" to count windows")
                status = r.ok ? .granted : Self.classify(r.error)
            } else {
                status = await Self.quietPermission(Self.diaBundleID)
            }
            var profiles: [String] = []
            if status == .granted {
                let r = await Self.osascript("""
                tell application id "\(Self.diaBundleID)"
                  if (count of windows) is 0 then return ""
                  set out to ""
                  repeat with p in profiles of window 1
                    set out to out & (name of p) & linefeed
                  end repeat
                  return out
                end tell
                """)
                if r.ok {
                    profiles = r.output.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                }
            }
            guard let self, !Task.isCancelled else { return }
            if self.automation != status { self.automation = status }
            if self.diaProfiles != profiles { self.diaProfiles = profiles }
        }
    }

    /// AEDeterminePermissionToAutomateTarget without asking the user (off the main thread:
    /// it can block while TCC answers).
    nonisolated static func quietPermission(_ bundleID: String) async -> Automation {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                var addr = AEAddressDesc()
                let made = bundleID.withCString { p in
                    AECreateDesc(DescType(typeApplicationBundleID), p, strlen(p), &addr)
                }
                guard made == noErr else { cont.resume(returning: .failed("AECreateDesc \(made)")); return }
                let st = AEDeterminePermissionToAutomateTarget(&addr, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
                AEDisposeDesc(&addr)
                switch st {
                case noErr: cont.resume(returning: .granted)
                case OSStatus(errAEEventNotPermitted): cont.resume(returning: .denied)
                case OSStatus(errAEEventWouldRequireUserConsent): cont.resume(returning: .notDetermined)
                case OSStatus(procNotFound): cont.resume(returning: .notRunning)
                default: cont.resume(returning: .failed("status \(st)"))
                }
            }
        }
    }

    nonisolated static func classify(_ err: String) -> Automation {
        if err.contains("-1743") || err.localizedCaseInsensitiveContains("not authorized") { return .denied }
        if err.contains("-600") { return .notRunning }
        return .failed(err.isEmpty ? "AppleScript failed" : err)
    }

    func openAutomationSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
    }

    // MARK: Dia extensions page

    /// Opens dia://extensions in a new tab of the named Dia profile (needs Automation).
    func openDiaExtensions(profile: String) {
        let name = profile.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        Task {
            let r = await Self.osascript("""
            tell application id "\(Self.diaBundleID)"
              activate
              if (count of windows) is 0 then make new window
              make new tab at end of tabs of (first profile of window 1 whose name is "\(name)") with properties {URL:"dia://extensions"}
            end tell
            """)
            if !r.ok {
                let a = Self.classify(r.error)
                lastActionError = a == .denied
                    ? "CutPad isn't allowed to control Dia. Allow it under Automation first."
                    : "Couldn't open Dia's extensions page: \(r.error)"
                if a == .denied { automation = .denied }
            } else {
                lastActionError = nil
            }
        }
    }

    // MARK: Screen Recording

    func requestScreenRecording() {
        if !CGRequestScreenCaptureAccess() {
            // Already asked once: macOS won't show the prompt again; take the user there.
            open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        }
        screenRecording = CGPreflightScreenCaptureAccess()
    }

    // MARK: Launch at login

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            lastActionError = nil
        } catch {
            lastActionError = "Launch at login: \(error.localizedDescription)"
        }
        loginItem = SMAppService.mainApp.status
    }

    func openLoginItemsSettings() { SMAppService.openSystemSettingsLoginItems() }

    // MARK: Helpers

    private func open(_ s: String) {
        if let u = URL(string: s) { NSWorkspace.shared.open(u) }
    }

    struct ScriptResult { var ok: Bool; var output: String; var error: String }

    /// Runs AppleScript in /usr/bin/osascript off the main thread (4 s timeout).
    nonisolated static func osascript(_ source: String, timeout: TimeInterval = 4) async -> ScriptResult {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                p.arguments = ["-e", source]
                let out = Pipe(), err = Pipe()
                p.standardOutput = out; p.standardError = err; p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch {
                    cont.resume(returning: ScriptResult(ok: false, output: "", error: error.localizedDescription)); return
                }
                let deadline = DispatchTime.now() + timeout
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.global().async { p.waitUntilExit(); done.signal() }
                if done.wait(timeout: deadline) == .timedOut {
                    p.terminate()
                    cont.resume(returning: ScriptResult(ok: false, output: "", error: "timed out")); return
                }
                let o = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                let e = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                cont.resume(returning: ScriptResult(ok: p.terminationStatus == 0, output: o, error: e))
            }
        }
    }
}
