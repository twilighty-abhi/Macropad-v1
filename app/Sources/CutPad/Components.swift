import AppKit
import CutPadSystem
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Text field with a live length counter

struct LimitedTextField: View {
    let title: String
    @Binding var text: String
    let limit: Int
    var prompt: String? = nil
    var uppercase = false

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 6) {
                TextField(title, text: Binding(get: { text }, set: { text = uppercase ? $0.uppercased() : $0 }),
                          prompt: prompt.map { Text($0) })
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                Text("\(text.count)/\(limit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(text.count > limit ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .frame(minWidth: 34, alignment: .trailing)
                    .help(text.count > limit ? "Too long: the device shows at most \(limit) characters" : "\(limit - text.count) characters left")
            }
        }
    }
}

// MARK: - Colours

extension Color {
    init(hex: String, fallback: Color = .gray) {
        if let (r, g, b) = hexColor(hex) { self = Color(.sRGB, red: r, green: g, blue: b) } else { self = fallback }
    }
    var hexString: String {
        let ns = NSColor(self).usingColorSpace(.sRGB) ?? .white
        let r = Int((ns.redComponent * 255).rounded()), g = Int((ns.greenComponent * 255).rounded()), b = Int((ns.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", max(0, min(255, r)), max(0, min(255, g)), max(0, min(255, b)))
    }
}

// MARK: - App icons / names for bundle IDs

@MainActor
enum AppInfo {
    private static var urlCache: [String: URL?] = [:]
    private static var iconCache: [String: NSImage] = [:]

    static func url(for bundleId: String) -> URL? {
        if let u = urlCache[bundleId] { return u }
        let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
        urlCache[bundleId] = u
        return u
    }

    static func name(for bundleId: String) -> String {
        if let u = url(for: bundleId) {
            return FileManager.default.displayName(atPath: u.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleId.split(separator: ".").last.map(String.init) ?? bundleId
    }

    /// Small (48 px, enough for 24 pt on Retina) bitmap copy of the app's icon. NSWorkspace
    /// icons carry every size up to 1024 px, so only the downscaled copy is cached, and the
    /// cache is dropped when the editor window closes.
    static func icon(for bundleId: String, points: CGFloat = 24) -> NSImage {
        let key = points == 24 ? bundleId : "\(bundleId)@\(Int(points))"
        if let i = iconCache[key] { return i }
        let full: NSImage
        if let u = url(for: bundleId) { full = NSWorkspace.shared.icon(forFile: u.path) }
        else { full = NSWorkspace.shared.icon(for: .applicationBundle) }
        let i = small(full, points: points)
        iconCache[key] = i
        return i
    }

    static func small(_ img: NSImage, points: CGFloat = 24, scale: CGFloat = 2) -> NSImage {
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

    static func clearCache() {
        iconCache.removeAll()
        urlCache.removeAll()
    }

    static var runningApps: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != nil && $0.processIdentifier != getpid() }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    /// NSOpenPanel for a .app; returns its bundle id.
    static func chooseApp() -> String? {
        let p = NSOpenPanel()
        p.allowedContentTypes = [.applicationBundle]
        p.directoryURL = URL(fileURLWithPath: "/Applications")
        p.allowsMultipleSelection = false
        p.prompt = "Choose"
        guard p.runModal() == .OK, let u = p.url else { return nil }
        return Bundle(url: u)?.bundleIdentifier
    }
}

struct AppIcon: View {
    let bundleId: String
    var size: CGFloat = 16
    var body: some View {
        Image(nsImage: AppInfo.icon(for: bundleId))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
            .help(AppInfo.name(for: bundleId))
    }
}

// MARK: - Shortcut recorder

/// Click, then press a key combination. Uses an NSEvent local monitor.
struct ShortcutRecorder: View {
    @Binding var keys: [String]
    @State private var recording = false
    @State private var monitor: Any?
    @State private var unsupported = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                recording ? stop() : start()
            } label: {
                HStack {
                    Image(systemName: recording ? "record.circle.fill" : "keyboard")
                        .foregroundStyle(recording ? .red : .secondary)
                    Text(display)
                        .font(.system(.body, design: .rounded).weight(.medium))
                        .foregroundStyle(keys.isEmpty && !recording ? .secondary : .primary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).padding(.vertical, 4)
                .frame(minWidth: 160)
                .background(RoundedRectangle(cornerRadius: 6).fill(recording ? Color.accentColor.opacity(0.15) : Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(recording ? Color.accentColor : Color.secondary.opacity(0.3)))
            }
            .buttonStyle(.plain)
            .help("Click, then press the shortcut on your Mac keyboard")
            if !keys.isEmpty && !recording {
                Button { keys = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Clear")
            }
        }
        .onDisappear { stop() }
    }

    private var display: String {
        if recording { return unsupported ? "Key not supported — try another" : "Type shortcut…" }
        return keys.isEmpty ? "Click to record" : KeyNames.chordString(keys)
    }

    private func start() {
        recording = true
        unsupported = false
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { e in
            if let name = KeyNames.name(forKeyCode: e.keyCode) {
                keys = KeyNames.modifiers(from: e.modifierFlags) + [name]
                stop()
            } else {
                unsupported = true
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        if let m = monitor { NSEvent.removeMonitor(m) }
        monitor = nil
        recording = false
    }
}

// MARK: - Misc

struct StatusDot: View {
    let color: Color
    var size: CGFloat = 8
    var body: some View { Circle().fill(color).frame(width: size, height: size) }
}

extension Binding {
    /// Binding to a non-optional view of an optional, with a default for when it's nil.
    static func unwrap(_ b: Binding<Value?>, default d: Value) -> Binding<Value> {
        Binding(get: { b.wrappedValue ?? d }, set: { b.wrappedValue = $0 })
    }
}
