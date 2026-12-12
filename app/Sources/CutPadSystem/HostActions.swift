// Executes {"type":"host"} actions (spec §2). nil = success, else a short error string.
import AppKit
import Foundation

enum HostActionRunnerImpl {
    static let shellTimeout: TimeInterval = 30
    static let appleScriptTimeout: TimeInterval = 30
    static let shortcutTimeout: TimeInterval = 60

    static let catalog: [(id: String, title: String, needsArg: Bool, argHint: String)] = [
        ("open_app", "Open App", true, "Bundle ID (com.apple.Music) or app path"),
        ("open_url", "Open URL", true, "https://example.com"),
        ("shell", "Run Shell Command", true, "Command, run with /bin/zsh -lc"),
        ("applescript", "Run AppleScript", true, "AppleScript source"),
        ("shortcut", "Run Shortcut", true, "Shortcuts.app shortcut name"),
        ("mic_toggle", "Toggle Mic Mute", false, ""),
        ("mic_mute", "Mute Mic", false, ""),
        ("mic_unmute", "Unmute Mic", false, ""),
        ("meeting_cam", "Meeting: Toggle Camera", false, ""),
        ("meeting_hand", "Meeting: Raise/Lower Hand", false, ""),
        ("meeting_leave", "Meeting: Leave Call", false, ""),
        ("meeting_screenshot", "Meeting: Screenshot Meeting Window", false, ""),
    ]

    @MainActor
    static func run(action: String, arg: String?, meeting: MeetingMonitor) async -> String? {
        let a = arg?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let needsArg = catalog.first { $0.id == action }?.needsArg ?? false
        if needsArg && a.isEmpty { return "\(action): missing arg" }
        switch action {
        case "open_app": return await openApp(a)
        case "open_url": return await openURL(a)
        case "shell":
            return await Subprocess.run("/bin/zsh", ["-lc", arg ?? ""], timeout: shellTimeout)
                .shortError("shell")
        case "applescript":
            return await Subprocess.run("/usr/bin/osascript", ["-"], stdin: arg ?? "",
                                        timeout: appleScriptTimeout).shortError("applescript")
        case "shortcut":
            return await Subprocess.run("/usr/bin/shortcuts", ["run", a], timeout: shortcutTimeout)
                .shortError("shortcut")
        case "mic_toggle":
            if let b = meeting.bridge, let call = b.activeCall {
                // The pad shows MUTED if the site OR the system mic is muted, so "toggle" from
                // that state must clear both, or the key could never show MIC ON again.
                if meeting.micMuted { return await unmuteBoth(meeting, b, call) }
                return await b.sendToActiveCall("mic_toggle")
            }
            return meeting.impl.setMicMuted(!meeting.impl.currentMuted(), meeting)
        case "mic_mute":
            if let b = meeting.bridge, b.activeCall != nil { return await b.sendToActiveCall("mic_mute") }
            return meeting.impl.setMicMuted(true, meeting)
        case "mic_unmute":
            if let b = meeting.bridge, let call = b.activeCall { return await unmuteBoth(meeting, b, call) }
            return meeting.impl.setMicMuted(false, meeting)
        case "meeting_screenshot":
            return await WindowScreenshot.captureMeetingWindow()
        case "meeting_cam", "meeting_hand", "meeting_leave":
            guard let b = meeting.bridge, b.activeCall != nil else { return MeetingBridge.noCallError }
            let cmd = ["meeting_cam": "cam_toggle", "meeting_hand": "hand_toggle", "meeting_leave": "leave"][action]!
            return await b.sendToActiveCall(cmd)
        default:
            return "unknown host action: \(action)"
        }
    }

    /// Unmute the call's mic (unless known live) and the system input (if muted).
    @MainActor
    static func unmuteBoth(_ meeting: MeetingMonitor, _ b: MeetingBridge, _ call: MeetingCall) async -> String? {
        var err: String?
        if meeting.micMuted { err = meeting.impl.setMicMuted(false, meeting) }
        if call.micOn != true, let e = await b.sendToActiveCall("mic_unmute") { err = e }
        return err
    }

    @MainActor
    static func openApp(_ arg: String) async -> String? {
        let ws = NSWorkspace.shared
        let url: URL
        if arg.hasPrefix("/") || arg.hasPrefix("~") || arg.hasSuffix(".app") {
            let path = (arg as NSString).expandingTildeInPath
            guard FileManager.default.fileExists(atPath: path) else { return "app not found: \(arg)" }
            url = URL(fileURLWithPath: path)
        } else if let u = ws.urlForApplication(withBundleIdentifier: arg) {
            url = u
        } else {
            return "app not found: \(arg)"
        }
        let cfg = NSWorkspace.OpenConfiguration()
        cfg.activates = true
        do {
            _ = try await ws.openApplication(at: url, configuration: cfg)
            return nil
        } catch {
            return "open_app: \(error.localizedDescription)"
        }
    }

    /// Extensions that run code or install things when opened.
    static let launchableExtensions: Set<String> = [
        "app", "command", "tool", "sh", "terminal", "workflow", "pkg", "mpkg", "scpt", "scptd",
        "applescript", "action", "prefpane", "osax", "fileloc", "inetloc", "webloc",
    ]

    /// open_url is for web pages, mail and app URL schemes; a `file:` URL that would launch
    /// something (app bundle, script, installer, executable) is refused. Use open_app / shell.
    static func refusedFileURL(_ url: URL) -> String? {
        let u = URL(fileURLWithPath: url.path).standardizedFileURL.resolvingSymlinksInPath()
        let path = u.path
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: path, isDirectory: &isDir)
        let refuse = launchableExtensions.contains(u.pathExtension.lowercased())
            || (exists && !isDir.boolValue && FileManager.default.isExecutableFile(atPath: path))
        return refuse ? "open_url: refusing to open \(u.lastPathComponent) (use open_app or shell)" : nil
    }

    @MainActor
    static func openURL(_ arg: String) async -> String? {
        guard let url = URL(string: arg), let scheme = url.scheme, !scheme.isEmpty else {
            return "bad URL: \(arg.prefix(60))"
        }
        if scheme.lowercased() == "file", let why = refusedFileURL(url) { return why }
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration()) { _, err in
                c.resume(returning: err == nil)
            }
        }
        return ok ? nil : "couldn't open URL"
    }
}
