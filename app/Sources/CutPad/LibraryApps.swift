// Installed apps (for the library's "Apps" presets and the editor's app picker), their
// icons (small, cached), and the user's Shortcuts.app shortcut names. All scans run once,
// off the main thread, and are cached for the life of the process.
import AppKit
import Foundation

struct LibraryApp: Hashable, Identifiable {
    let bundleID: String
    let name: String
    let path: String
    var id: String { bundleID }
}

enum LibraryApps {
    private static let lock = NSLock()
    private static var _apps: [LibraryApp]?
    private static var scanning = false

    /// Folders scanned (one level, plus one level of sub-folders like /Applications/Utilities).
    static var roots: [String] {
        ["/Applications", NSHomeDirectory() + "/Applications", "/System/Applications",
         "/System/Applications/Utilities", "/System/Library/CoreServices/Applications"]
    }

    /// The cached scan, or nil until the first scan finishes.
    static var cached: [LibraryApp]? { lock.lock(); defer { lock.unlock() }; return _apps }

    /// Starts a background scan if none has run; `done` runs on the main thread afterwards.
    static func ensureScanned(_ done: (@MainActor () -> Void)? = nil) {
        lock.lock()
        if _apps != nil || scanning { lock.unlock(); return }
        scanning = true
        lock.unlock()
        DispatchQueue.global(qos: .userInitiated).async {
            let list = scan()
            lock.lock(); _apps = list; scanning = false; lock.unlock()
            DispatchQueue.main.async { MainActor.assumeIsolated { done?() } }
        }
    }

    /// Synchronous scan (self-tests / first use when the async one hasn't finished).
    @discardableResult
    static func scanNow() -> [LibraryApp] {
        if let a = cached { return a }
        let list = scan()
        lock.lock(); _apps = list; lock.unlock()
        return list
    }

    static func scan() -> [LibraryApp] {
        let fm = FileManager.default
        var seen = Set<String>(), out: [LibraryApp] = []
        func add(_ url: URL) {
            guard let b = Bundle(url: url), let id = b.bundleIdentifier, !seen.contains(id) else { return }
            // Skip helper/background-only apps.
            let info = b.infoDictionary ?? [:]
            if (info["LSUIElement"] as? Bool) == true || (info["LSUIElement"] as? String) == "1" { return }
            if (info["LSBackgroundOnly"] as? Bool) == true { return }
            seen.insert(id)
            out.append(LibraryApp(bundleID: id, name: displayName(url: url, bundle: b), path: url.path))
        }
        for root in roots {
            guard let items = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: root), includingPropertiesForKeys: nil,
                                                          options: [.skipsHiddenFiles]) else { continue }
            for u in items {
                if u.pathExtension == "app" { add(u) }
                else if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                        let sub = try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
                    for s in sub where s.pathExtension == "app" { add(s) }
                }
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private static func displayName(url: URL, bundle: Bundle) -> String {
        let info = bundle.localizedInfoDictionary ?? [:]
        let base = bundle.infoDictionary ?? [:]
        if let n = (info["CFBundleDisplayName"] ?? base["CFBundleDisplayName"]) as? String, !n.isEmpty { return n }
        return url.deletingPathExtension().lastPathComponent
    }

    static func app(bundleID: String) -> LibraryApp? {
        if let a = cached?.first(where: { $0.bundleID == bundleID }) { return a }
        guard let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
        let b = Bundle(url: u)
        return LibraryApp(bundleID: bundleID, name: b.map { displayName(url: u, bundle: $0) } ?? u.deletingPathExtension().lastPathComponent,
                          path: u.path)
    }

    /// Human name for an open_app arg (bundle ID or path); falls back to the ID's last part.
    static func displayName(for arg: String) -> String {
        if arg.hasPrefix("/") || arg.hasPrefix("~") || arg.hasSuffix(".app") {
            return ((arg as NSString).lastPathComponent as NSString).deletingPathExtension
        }
        if let a = app(bundleID: arg) { return a.name }
        return arg.split(separator: ".").last.map(String.init) ?? arg
    }

    // MARK: Icons

    private static let iconCache = NSCache<NSString, NSImage>()

    /// A small (bitmap, 2×) icon for an app path or bundle ID. Cached.
    @MainActor
    static func icon(forPathOrID s: String, points: CGFloat = 20) -> NSImage {
        let key = "\(s)@\(Int(points))" as NSString
        if let i = iconCache.object(forKey: key) { return i }
        var path: String?
        if s.hasPrefix("/") { path = s }
        else if let a = cached?.first(where: { $0.bundleID == s }) { path = a.path }
        else { path = NSWorkspace.shared.urlForApplication(withBundleIdentifier: s)?.path }
        let full = path.map { NSWorkspace.shared.icon(forFile: $0) } ?? NSWorkspace.shared.icon(for: .applicationBundle)
        let img = downscale(full, points: points)
        iconCache.setObject(img, forKey: key)
        return img
    }

    static func downscale(_ img: NSImage, points: CGFloat, scale: CGFloat = 2) -> NSImage {
        let px = Int(points * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return img }
        rep.size = NSSize(width: points, height: points)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .high
        img.draw(in: NSRect(x: 0, y: 0, width: points, height: points))
        NSGraphicsContext.restoreGraphicsState()
        let out = NSImage(size: rep.size)
        out.addRepresentation(rep)
        return out
    }

    /// NSOpenPanel for a .app; returns its bundle ID (or the path when it has none).
    @MainActor
    static func chooseApp() -> String? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.applicationBundle]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowsMultipleSelection = false
        p.prompt = "Choose"
        guard p.runModal() == .OK, let u = p.url else { return nil }
        return Bundle(url: u)?.bundleIdentifier ?? u.path
    }
}

// MARK: - Shortcuts.app

/// Names from `/usr/bin/shortcuts list`, loaded once off the main thread.
@MainActor
final class LibraryShortcuts: ObservableObject {
    static let shared = LibraryShortcuts()
    @Published private(set) var names: [String] = []
    @Published private(set) var loaded = false
    private var loading = false
    private init() {}

    func load(force: Bool = false) {
        guard !loading, force || !loaded else { return }
        loading = true
        DispatchQueue.global(qos: .userInitiated).async {
            let list = Self.runList()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.names = list; self.loaded = true; self.loading = false
                }
            }
        }
    }

    nonisolated static func runList() -> [String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
        p.arguments = ["list"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return [] }
        // Bounded wait: `shortcuts` can hang if the Shortcuts daemon is wedged.
        let deadline = Date().addingTimeInterval(10)
        var data = Data()
        let reader = DispatchQueue(label: "shortcuts-list")
        let group = DispatchGroup()
        group.enter()
        reader.async { data = pipe.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        if group.wait(timeout: .now() + deadline.timeIntervalSinceNow) == .timedOut { p.terminate(); return [] }
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}
