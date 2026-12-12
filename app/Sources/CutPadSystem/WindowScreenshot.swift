// "meeting_screenshot": capture only the meeting's browser window (no click, no shadow),
// saved where macOS saves screenshots. Needs Screen Recording permission for CutPad
// (macOS asks the first time).
import AppKit
import CoreGraphics
import Foundation

enum WindowScreenshot {
    /// Browsers to look in, most likely first (the user's meetings are in Dia).
    static let browserBundles = ["company.thebrowser.dia", "com.google.Chrome", "com.brave.Browser",
                                 "com.microsoft.edgemac", "company.thebrowser.Browser", "com.apple.Safari"]

    /// The on-screen window of a meeting, best guess first:
    /// 1. a browser window whose title looks like a call ("Meet – …", "Zoom …") — titles are
    ///    only visible once Screen Recording is allowed;
    /// 2. else the frontmost normal window of the first running browser.
    static func meetingWindowID() -> CGWindowID? {
        guard let info = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                    kCGNullWindowID) as? [[String: Any]] else { return nil }
        // uniquingKeysWith: several apps can report the same pid (e.g. -1 while launching).
        let pids: [pid_t: String] = Dictionary(NSWorkspace.shared.runningApplications
            .compactMap { app in app.bundleIdentifier.map { (app.processIdentifier, $0) } },
            uniquingKeysWith: { a, _ in a })
        // Normal app windows (layer 0) of reasonable size, in front-to-back order.
        let windows = info.filter { w in
            (w[kCGWindowLayer as String] as? Int) == 0 &&
            ((w[kCGWindowBounds as String] as? [String: Any])?["Height"] as? Double ?? 0) > 200
        }
        func bundle(_ w: [String: Any]) -> String? {
            (w[kCGWindowOwnerPID as String] as? pid_t).flatMap { pids[$0] }
        }
        for w in windows where browserBundles.contains(bundle(w) ?? "") {
            let title = (w[kCGWindowName as String] as? String) ?? ""
            // Meet call windows are titled "Meet – abc-defg-hij"; Zoom web client "Zoom …".
            if title.hasPrefix("Meet – ") || title.hasPrefix("Meet - ") || title.contains("Zoom") {
                return w[kCGWindowNumber as String] as? CGWindowID
            }
        }
        for b in browserBundles {
            if let w = windows.first(where: { bundle($0) == b }) {
                return w[kCGWindowNumber as String] as? CGWindowID
            }
        }
        return nil
    }

    /// Folder macOS uses for screenshots (com.apple.screencapture location), else Desktop.
    static func saveFolder() -> URL {
        if let loc = UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location") {
            let url = URL(fileURLWithPath: (loc as NSString).expandingTildeInPath, isDirectory: true)
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue { return url }
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop", isDirectory: true)
    }

    /// nil on success, else a short error.
    static func captureMeetingWindow() async -> String? {
        if !CGPreflightScreenCaptureAccess() {
            CGRequestScreenCaptureAccess()   // shows the macOS prompt once
            return "allow Screen Recording for CutPad in System Settings, then press again"
        }
        guard let id = meetingWindowID() else { return "no browser window found" }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let file = saveFolder().appendingPathComponent("Meeting \(f.string(from: Date())).png")
        // -l window id, -o no shadow, -x no sound.
        let r = await Subprocess.run("/usr/sbin/screencapture", ["-x", "-o", "-l", String(id), file.path], timeout: 10)
        if let e = r.shortError("screencapture") { return e }
        return FileManager.default.fileExists(atPath: file.path) ? nil : "screenshot not saved"
    }
}
