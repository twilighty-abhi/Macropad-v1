// Friendly pickers used by ActionEditor: the keyboard recorder, the app picker, the URL
// field and the Shortcuts picker.
import AppKit
import CutPadSystem
import SwiftUI

// MARK: - Keyboard recorder

/// One click, press the chord, done. Shows the chord as keycaps (⌘ ⇧ 4).
struct ActionKeyRecorder: View {
    @Binding var keys: [String]
    /// Set to true to start recording right away (e.g. the user just picked "Press keys").
    var startNow: Binding<Bool> = .constant(false)
    @State private var recording = false
    @State private var monitor: Any?
    @State private var unsupported = false

    var body: some View {
        HStack(spacing: 6) {
            Button { recording ? stop() : start() } label: {
                HStack(spacing: 6) {
                    Image(systemName: recording ? "record.circle.fill" : "keyboard")
                        .foregroundStyle(recording ? Color.red : Color.secondary)
                        .symbolEffect(.pulse, isActive: recording)
                    if recording {
                        Text(unsupported ? "That key isn't supported" : "Press a shortcut…")
                            .foregroundStyle(unsupported ? Color.orange : Color.primary)
                    } else if keys.isEmpty {
                        Text("Click, then press keys").foregroundStyle(.secondary)
                    } else {
                        ActionKeycaps(keys: keys)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).frame(minWidth: 170, minHeight: 28)
                .background(RoundedRectangle(cornerRadius: 7)
                    .fill(recording ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 7)
                    .strokeBorder(recording ? Color.accentColor : Color.secondary.opacity(0.35), lineWidth: recording ? 1.5 : 1))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(recording ? "Press the key combination now (click to cancel)" : "Click, then press the shortcut on your Mac keyboard")
            if !keys.isEmpty && !recording {
                Button { keys = [] } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).help("Clear")
            }
        }
        .onAppear { if startNow.wrappedValue { startNow.wrappedValue = false; start() } }
        .onChange(of: startNow.wrappedValue) { _, v in if v { startNow.wrappedValue = false; start() } }
        .onDisappear { stop() }
    }

    private func start() {
        guard monitor == nil else { return }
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

/// A chord drawn as small keycaps.
struct ActionKeycaps: View {
    let keys: [String]
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, s in
                Text(s)
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 20)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color(nsColor: .windowBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.secondary.opacity(0.4)))
            }
        }
    }
    private var parts: [String] {
        let order = ["CTRL", "OPT", "SHIFT", "CMD"]
        let canon: (String) -> String = { k in
            switch k.uppercased() { case "GUI", "COMMAND": return "CMD"; case "ALT", "OPTION": return "OPT"; case "CONTROL": return "CTRL"; default: return k.uppercased() }
        }
        let c = keys.map(canon)
        return order.filter(c.contains).map(KeyNames.symbol(for:)) + c.filter { !order.contains($0) }.map(KeyNames.symbol(for:))
    }
}

// MARK: - App picker

/// Shows the chosen app (icon + name); click for a searchable list of installed apps.
struct ActionAppPicker: View {
    @Binding var arg: String
    @State private var open = false

    var body: some View {
        HStack(spacing: 6) {
            Button { open.toggle() } label: {
                HStack(spacing: 6) {
                    if arg.isEmpty {
                        Image(systemName: "app.dashed").frame(width: 18, height: 18)
                        Text("Choose an app…").foregroundStyle(.secondary)
                    } else {
                        Image(nsImage: LibraryApps.icon(forPathOrID: arg, points: 18)).frame(width: 18, height: 18)
                        Text(LibraryApps.displayName(for: arg)).lineLimit(1)
                        if !arg.hasPrefix("/") && LibraryApps.app(bundleID: arg) == nil {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Not installed on this Mac")
                        }
                    }
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                ActionAppList { id in arg = id; open = false }
            }
        }
    }
}

struct ActionAppList: View {
    var pick: (String) -> Void
    @State private var query = ""
    @State private var apps: [LibraryApp] = LibraryApps.cached ?? []

    private var filtered: [LibraryApp] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return apps }
        return apps.filter { $0.name.lowercased().contains(q) || $0.bundleID.lowercased().contains(q) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search apps", text: $query).textFieldStyle(.plain)
                    .onSubmit { if let f = filtered.first { pick(f.bundleID) } }
            }
            .padding(8)
            Divider()
            if apps.isEmpty {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, minHeight: 120)
            } else if filtered.isEmpty {
                Text("No app named “\(query)”").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 120)
            } else {
                List(filtered) { a in
                    Button { pick(a.bundleID) } label: {
                        HStack(spacing: 8) {
                            Image(nsImage: LibraryApps.icon(forPathOrID: a.path.isEmpty ? a.bundleID : a.path, points: 18))
                                .frame(width: 18, height: 18)
                            Text(a.name).lineLimit(1)
                            Spacer()
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .listStyle(.plain)
            }
            Divider()
            HStack {
                Button("Choose…") { if let id = LibraryApps.chooseApp() { pick(id) } }
                Spacer()
                Text("\(apps.count) apps").font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
        }
        .frame(width: 280, height: 360)
        .onAppear {
            if apps.isEmpty { LibraryApps.ensureScanned { apps = LibraryApps.cached ?? [] } }
            if apps.isEmpty, let c = LibraryApps.cached { apps = c }
        }
    }
}

// MARK: - URL

struct ActionURLField: View {
    @Binding var url: String

    var body: some View {
        LabeledContent("Website") {
            HStack {
                TextField("https://example.com", text: $url)
                    .textFieldStyle(.roundedBorder).labelsHidden()
                    .onSubmit { url = Self.normalize(url) }
                Button { if let u = URL(string: Self.normalize(url)) { NSWorkspace.shared.open(u) } } label: {
                    Image(systemName: "arrow.up.right.square")
                }
                .buttonStyle(.borderless).help("Open it now to check").disabled(!Self.isValid(url))
            }
        }
        if !url.isEmpty && url != "https://" && !Self.isValid(url) {
            Text("That doesn't look like a web address.").font(.caption).foregroundStyle(.orange)
        }
    }

    /// Adds https:// when the scheme is missing ("youtube.com" → "https://youtube.com").
    static func normalize(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t.contains("://") || t.hasPrefix("mailto:") { return t }
        return "https://" + t
    }

    static func isValid(_ s: String) -> Bool {
        guard let u = URL(string: normalize(s)), let scheme = u.scheme, !scheme.isEmpty else { return false }
        return scheme != "https" && scheme != "http" ? true : (u.host?.contains(".") ?? false)
    }
}

// MARK: - Shortcuts

struct ActionShortcutPicker: View {
    @Binding var name: String
    @ObservedObject private var list = LibraryShortcuts.shared

    var body: some View {
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
            TextField("Shortcut name", text: $name).textFieldStyle(.roundedBorder).labelsHidden()
            Menu {
                if !list.loaded {
                    Text("Loading your shortcuts…")
                } else if list.names.isEmpty {
                    Text("No shortcuts found")
                } else {
                    ForEach(list.names, id: \.self) { n in Button(n) { name = n } }
                }
                Divider()
                Button("Open Shortcuts") {
                    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.shortcuts") {
                        NSWorkspace.shared.openApplication(at: u, configuration: .init())
                    }
                }
                Button("Reload List") { list.load(force: true) }
            } label: {
                if list.loaded { Image(systemName: "bolt.horizontal.fill") } else { ProgressView().controlSize(.mini) }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Pick one of your shortcuts")
        }
        .onAppear { list.load() }
        if list.loaded, !name.isEmpty, !list.names.isEmpty, !list.names.contains(name) {
            Text("No shortcut named “\(name)” on this Mac yet.").font(.caption).foregroundStyle(.orange)
        }
      }
    }
}
