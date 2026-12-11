// Open browser tab URLs via AppleScript (osascript), only for browsers already running.
import AppKit
import Foundation

enum BrowserTabsImpl {
    /// Bundle ids of scriptable browsers. All use the `URL of every tab of every window` form.
    static let browsers: [(bundleId: String, name: String)] = [
        ("company.thebrowser.dia", "Dia"),
        ("com.google.Chrome", "Google Chrome"),
        ("com.brave.Browser", "Brave"),
        ("com.microsoft.edgemac", "Microsoft Edge"),
        ("company.thebrowser.Browser", "Arc"),
        ("com.apple.Safari", "Safari"),
    ]

    static let perBrowserTimeout: TimeInterval = 4

    /// Last per-browser outcome, for diagnostics: bundle id -> nil (ok) or error text.
    nonisolated(unsafe) static var lastErrors: [String: String] = [:]
    private static let errLock = NSLock()

    static func runningBrowserIds() -> [String] {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        return browsers.map { $0.bundleId }.filter { running.contains($0) }
    }

    static func script(for bundleId: String) -> String {
        """
        set AppleScript's text item delimiters to linefeed
        set out to ""
        tell application id "\(bundleId)"
            set winUrls to URL of every tab of every window
        end tell
        repeat with w in winUrls
            set out to out & ((contents of w) as text) & linefeed
        end repeat
        return out
        """
    }

    static func urls(for bundleId: String) async -> [URL] {
        let r = await Subprocess.run("/usr/bin/osascript", ["-"], stdin: script(for: bundleId),
                                     timeout: perBrowserTimeout)
        errLock.withLock { lastErrors[bundleId] = r.shortError("osascript") ?? "ok" }
        guard r.status == 0, !r.timedOut else { return [] }
        return r.stdout.split(whereSeparator: \.isNewline).compactMap { line in
            let s = line.trimmingCharacters(in: .whitespaces)
            guard let u = URL(string: s), let scheme = u.scheme?.lowercased(),
                  scheme == "http" || scheme == "https", u.host != nil else { return nil }
            return u
        }
    }

    static func openTabURLs() async -> [URL] {
        let ids = runningBrowserIds()
        if ids.isEmpty { return [] }
        let results = await withTaskGroup(of: (Int, [URL]).self) { group in
            for (i, id) in ids.enumerated() {
                group.addTask { (i, await urls(for: id)) }
            }
            var acc: [(Int, [URL])] = []
            for await r in group { acc.append(r) }
            return acc
        }
        // Keep browser priority order (Dia, Chrome, ...).
        return results.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
    }
}
