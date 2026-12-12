// Fallback meeting control when the browser extension (spec §6) is not connected:
// find the Meet/Zoom call tab via AppleScript, bring it to the front, have the pad type the
// site's own shortcut (KEYS line, spec §8), then return to the app the user was in.
import AppKit
import Foundation

public enum MeetingTabControl {
    public struct Tab: Equatable {
        public let bundleID: String
        public let appName: String
        public let window: Int
        public let tab: Int
        public let site: String   // "meet" | "zoom"
        /// Dia only: tab id and profile name (Dia's windows list only the active profile's tabs).
        public var tabID: String = ""
        public var profile: String = ""
    }

    /// Chromium browsers whose AppleScript dictionary lists windows/tabs with URLs.
    static let browsers: [(bundleID: String, name: String)] = [
        ("company.thebrowser.dia", "Dia"),
        ("com.google.Chrome", "Google Chrome"),
        ("com.brave.Browser", "Brave Browser"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("company.thebrowser.Browser", "Arc"),
    ]

    /// Site shortcuts. Meet's are Google's documented ones; Zoom web client uses Option chords.
    static let shortcuts: [String: [String: [String]]] = [
        "meet": ["mic_toggle": ["CMD", "D"], "meeting_cam": ["CMD", "E"],
                 "meeting_hand": ["CTRL", "CMD", "H"], "meeting_leave": ["CMD", "W"]],
        "zoom": ["mic_toggle": ["OPT", "A"], "meeting_cam": ["OPT", "V"],
                 "meeting_hand": ["OPT", "Y"], "meeting_leave": ["CMD", "W"]],
    ]

    /// Returned when the call is in a browser where only the extension can control it.
    public static let needsExtensionError = "the meeting is in Dia: install the CutPad browser extension"

    /// Off in the self-test so it never reads or drives the user's real browsers.
    nonisolated(unsafe) public static var enabled = true

    public static func handles(_ action: String) -> Bool { enabled && shortcuts["meet"]?[action] != nil }

    /// "meet" for a Meet call URL (meet.google.com/abc-defg-hij), "zoom" for the Zoom web
    /// client (…zoom.us/wc/…), else nil. Landing pages don't count.
    public static func site(of urlString: String) -> String? {
        guard let u = URL(string: urlString), let host = u.host?.lowercased() else { return nil }
        if host == "meet.google.com",
           u.path.range(of: "^/[a-z]{3}-[a-z]{4}-[a-z]{3}", options: .regularExpression) != nil {
            return "meet"
        }
        if host == "zoom.us" || host.hasSuffix(".zoom.us"), u.path.contains("/wc/") { return "zoom" }
        return nil
    }

    /// First meeting tab in a running browser (frontmost browser first).
    public static func findMeetingTab() async -> Tab? {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let order = browsers.filter { running.contains($0.bundleID) }
            .sorted { a, _ in a.bundleID == front }
        for b in order {
            let isDia = b.bundleID == "company.thebrowser.dia"
            let sep = "(character id 9)"
            let script = isDia ? """
            tell application "Dia"
              set out to ""
              repeat with w in windows
                repeat with p in profiles of w
                  repeat with t in tabs of p
                    set out to out & (name of p) & \(sep) & (id of t) & \(sep) & (URL of t) & linefeed
                  end repeat
                end repeat
              end repeat
              return out
            end tell
            """ : """
            tell application "\(b.name)"
              set out to ""
              set wi to 0
              repeat with w in windows
                set wi to wi + 1
                set ti to 0
                repeat with t in tabs of w
                  set ti to ti + 1
                  set out to out & wi & \(sep) & ti & \(sep) & (URL of t) & linefeed
                end repeat
              end repeat
              return out
            end tell
            """
            let r = await Subprocess.run("/usr/bin/osascript", ["-"], stdin: script, timeout: 4)
            guard r.status == 0 else { continue }
            for line in r.stdout.split(separator: "\n") {
                let f = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard f.count == 3, let s = site(of: f[2]) else { continue }
                if isDia {
                    return Tab(bundleID: b.bundleID, appName: b.name, window: 0, tab: 0, site: s,
                               tabID: f[1], profile: f[0])
                }
                guard let w = Int(f[0]), let t = Int(f[1]) else { continue }
                return Tab(bundleID: b.bundleID, appName: b.name, window: w, tab: t, site: s)
            }
        }
        return nil
    }

    static func focus(_ t: Tab) async -> Bool {
        let script: String
        var args: [String] = []
        if t.bundleID == "company.thebrowser.dia" {
            // Profile name and tab id come from the browser: pass them as arguments, never
            // spliced into the source (a quote or backslash in a profile name would break out).
            args = [t.profile, t.tabID]
            script = """
            on run argv
              set profName to item 1 of argv
              set tabID to item 2 of argv
              tell application "Dia"
                activate
                repeat with w in windows
                  repeat with p in profiles of w
                    if name of p is profName then
                      focus (first tab of p whose id is tabID)
                      return
                    end if
                  end repeat
                end repeat
                error "meeting tab not found"
              end tell
            end run
            """
        } else {
            // appName is from the static `browsers` table; window/tab are Ints.
            script = """
            tell application "\(t.appName)"
              set active tab index of window \(t.window) to \(t.tab)
              set index of window \(t.window) to 1
              activate
            end tell
            """
        }
        return await Subprocess.run("/usr/bin/osascript", ["-"] + args, stdin: script, timeout: 4).status == 0
    }

    /// Bring the meeting tab forward, wait until its browser is really frontmost (never type
    /// a chord like ⌘W into another app), press the site's shortcut via `press`, then
    /// reactivate the app the user was in. Returns nil on success or a short error.
    @MainActor
    public static func perform(_ action: String, press: @escaping ([String]) -> Void) async -> String? {
        guard let tab = await findMeetingTab() else { return MeetingBridge.noCallError }
        // Dia binds ⌘E (and other Meet shortcuts) to its own commands (verified live: ⌘E opened
        // Dia's chat), so typed shortcuts can't drive a meeting in Dia. Use the extension there.
        if tab.bundleID == "company.thebrowser.dia" { return needsExtensionError }
        guard let chord = shortcuts[tab.site]?[action] else { return "no shortcut for \(action)" }
        let previous = NSWorkspace.shared.frontmostApplication
        guard await focus(tab) else { return "couldn't focus the \(tab.site) tab" }
        var ready = false
        for _ in 0..<20 {   // up to 1 s
            if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == tab.bundleID { ready = true; break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        guard ready else { return "browser didn't come to the front" }
        try? await Task.sleep(nanoseconds: 250_000_000)   // let the page take keyboard focus
        press(chord)
        if let prev = previous, prev.bundleIdentifier != tab.bundleID,
           prev.bundleIdentifier != Bundle.main.bundleIdentifier {
            try? await Task.sleep(nanoseconds: 300_000_000)
            prev.activate()
        }
        return nil
    }
}
