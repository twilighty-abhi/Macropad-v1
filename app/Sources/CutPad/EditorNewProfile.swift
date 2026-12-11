// New-profile sheet: 1) for which app (running / installed / any), 2) start from a template,
// a blank pad or a copy of the current profile. Creates the profile (undoable) and selects it.
import AppKit
import SwiftUI

struct InstalledApp: Identifiable, Hashable, Sendable {
    let id: String      // bundle id
    let name: String
    let path: String
}

enum NewProfileStart: Hashable {
    case blank
    case copy
    case template(String)
}

struct NewProfileSheet: View {
    @ObservedObject var editor: EditorModel
    @EnvironmentObject var store: ProfileStore
    @ObservedObject private var catalog = PresetCatalog.shared
    @Environment(\.dismiss) private var dismiss

    @State private var step = 0
    @State private var search = ""
    /// "" = any app / manual.
    @State private var app: String? = nil
    @State private var installed: [InstalledApp] = []
    @State private var running: [InstalledApp] = []
    @State private var extra: InstalledApp?
    @State private var start: NewProfileStart = .blank

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            Group {
                if step == 0 { appStep } else { startStep }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            footer
        }
        .frame(width: 640, height: 540)
        .task { await load() }
    }

    // MARK: Header / footer

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: step == 0 ? "app.badge" : "square.grid.3x2")
                .font(.system(size: 22)).foregroundStyle(Color.accentColor)
                .frame(width: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(step == 0 ? "New Profile: for which app?" : "Start from").font(.title3.weight(.semibold))
                Text(step == 0 ? "The pad switches to this profile when the app is in front."
                               : "Pick a ready-made layout. You can change every key afterwards.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Text("Step \(step + 1) of 2").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(16)
    }

    private var footer: some View {
        HStack {
            if step == 1, let a = app {
                summaryChip(a)
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            if step == 1 { Button("Back") { step = 0 } }
            if step == 0 {
                Button("Next") { step = 1; preselectTemplate() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(app == nil)
            } else {
                Button("Create Profile") { create() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(14)
    }

    @ViewBuilder private func summaryChip(_ a: String) -> some View {
        HStack(spacing: 6) {
            if a.isEmpty {
                Image(systemName: "square.grid.3x2.fill")
            } else {
                Image(nsImage: AppInfo.icon(for: a, points: 32)).resizable().frame(width: 18, height: 18)
            }
            Text("\(derivedName) · \(a.isEmpty ? "any app" : appName(a))").font(.callout)
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(Color.secondary.opacity(0.12)))
    }

    // MARK: Step 1: app

    private var filtered: (running: [InstalledApp], installed: [InstalledApp]) {
        let t = search.trimmingCharacters(in: .whitespaces).lowercased()
        func ok(_ a: InstalledApp) -> Bool { t.isEmpty || a.name.lowercased().contains(t) || a.id.lowercased().contains(t) }
        let r = running.filter(ok)
        let ids = Set(r.map(\.id))
        return (r, installed.filter { ok($0) && !ids.contains($0.id) })
    }

    private var appStep: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search apps", text: $search).textFieldStyle(.plain)
                Button("Choose Other App…") {
                    if let id = AppInfo.chooseApp() {
                        let a = InstalledApp(id: id, name: AppInfo.name(for: id), path: AppInfo.url(for: id)?.path ?? "")
                        if !installed.contains(a) && !running.contains(a) { extra = a }
                        app = id
                    }
                }
                .controlSize(.small)
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            List(selection: $app) {
                if search.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "square.grid.3x2.fill").font(.system(size: 16)).foregroundStyle(Color.accentColor)
                            .frame(width: 24, height: 24)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Any app / manual").fontWeight(.medium)
                            Text("Pick it with the knob, or pin it for meetings").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .tag("")
                    if let e = extra { appRow(e).tag(e.id) }
                }
                let f = filtered
                if !f.running.isEmpty {
                    Section("Running") { ForEach(f.running) { appRow($0).tag($0.id) } }
                }
                Section(installed.isEmpty ? "Installed (loading…)" : "Installed") {
                    ForEach(f.installed) { appRow($0).tag($0.id) }
                }
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: String.self) { _ in } primaryAction: { sel in
                if let s = sel.first { app = s; step = 1; preselectTemplate() }
            }
        }
    }

    private func appRow(_ a: InstalledApp) -> some View {
        HStack(spacing: 10) {
            Image(nsImage: AppInfo.icon(for: a.id, points: 32)).resizable().interpolation(.high)
                .frame(width: 24, height: 24)
            VStack(alignment: .leading, spacing: 1) {
                Text(a.name)
                Text(a.id).font(.caption.monospaced()).foregroundStyle(.secondary)
            }
            Spacer()
            if store.doc.profiles.contains(where: { $0.apps.contains(a.id) }) {
                Text("has a profile").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 1)
    }

    // MARK: Step 2: start from

    private var current: Profile? { editor.selectedProfile }

    private var startStep: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 180), spacing: 12)], spacing: 12) {
                card(.blank, title: "Blank", symbol: "square.dashed", summary: "Six empty keys and a volume knob.",
                     labels: (1...6).map { _ in "" })
                if let c = current {
                    card(.copy, title: "Copy of \(c.name.isEmpty ? c.id : c.name)", symbol: "plus.square.on.square",
                         summary: "Same keys and knob as the profile you're editing.", labels: c.keys.map(\.label))
                }
                ForEach(catalog.templates) { t in
                    card(.template(t.id), title: t.title, symbol: t.symbol, summary: t.summary, labels: t.keys.map(\.label))
                }
            }
            .padding(16)
        }
    }

    private func card(_ s: NewProfileStart, title: String, symbol: String, summary: String, labels: [String]) -> some View {
        let on = start == s
        return Button { start = s } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.accentColor)
                    Spacer()
                    if on { Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.accentColor) }
                }
                // Mini key grid with the labels as the OLED shows them.
                Grid(horizontalSpacing: 3, verticalSpacing: 3) {
                    ForEach(0..<2, id: \.self) { r in
                        GridRow {
                            ForEach(0..<3, id: \.self) { c in
                                let i = r * 3 + c
                                Text(i < labels.count ? String(labels[i].prefix(Limits.keyLabel)) : "")
                                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, minHeight: 20)
                                    .background(RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.22)))
                            }
                        }
                    }
                }
                .padding(5)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(white: 0.1)))
                Text(title).font(.headline).lineLimit(1)
                Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2, reservesSpace: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(on ? Color.accentColor : Color.secondary.opacity(0.2), lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .simultaneousGesture(TapGesture(count: 2).onEnded { start = s; create() })
    }

    private func preselectTemplate() {
        guard let a = app, !a.isEmpty else { return }
        let words = appName(a).lowercased().split(separator: " ").map(String.init).filter { $0.count >= 3 }
        if let t = catalog.templates.first(where: { t in
            let hay = (t.title + " " + t.summary + " " + t.id).lowercased()
            return words.contains { hay.contains($0) }
        }) { start = .template(t.id) }
        else if let g = catalog.templates.first(where: { $0.id.contains("generic") }) { start = .template(g.id) }
    }

    // MARK: Create

    private func appName(_ id: String) -> String {
        (running + installed + [extra].compactMap { $0 }).first { $0.id == id }?.name ?? AppInfo.name(for: id)
    }

    private var derivedName: String {
        guard let a = app, !a.isEmpty else { return "NEW" }
        return Self.profileName(from: appName(a))
    }

    /// "DaVinci Resolve" → "DAVINCI", "Final Cut Pro" → "FINAL CUT", "Microsoft Word" → "WORD".
    static func profileName(from appName: String) -> String {
        let vendors: Set<String> = ["MICROSOFT", "GOOGLE", "ADOBE", "APPLE", "AFFINITY", "BLACKMAGIC"]
        let cleaned = String(appName.uppercased().map { (c: Character) -> Character in
            c.isASCII && (c.isLetter || c.isNumber) ? c : " "
        })
        var words = cleaned.split(separator: " ").map(String.init)
        if words.count > 1, vendors.contains(words[0]) { words.removeFirst() }
        var out = ""
        for w in words {
            let next = out.isEmpty ? w : out + " " + w
            if next.count <= Limits.profileName { out = next } else { break }
        }
        if out.isEmpty { out = String((words.first ?? "NEW").prefix(Limits.profileName)) }
        return out
    }

    private func create() {
        let name = derivedName
        var p = Profile.blank(id: store.uniqueId(base: name.isEmpty ? "profile" : name), name: name)
        let used = Set(store.doc.profiles.map { $0.color.uppercased() })
        p.color = ProfileSettings.palette.first { !used.contains($0) } ?? ProfileSettings.palette[store.doc.profiles.count % ProfileSettings.palette.count]
        if let a = app, !a.isEmpty { p.apps = [a] }
        switch start {
        case .blank: break
        case .copy:
            if let c = current { p.knob = c.knob; p.keys = c.keys; p.onEnter = c.onEnter }
        case .template(let id):
            if let t = catalog.template(id: id) {
                p.knob = t.knob
                p.keys = Array((t.keys + Array(repeating: Key(), count: 6)).prefix(6))
            }
        }
        let after = editor.selectedUID.flatMap { store.index(of: $0) }
        editor.editDoc("New Profile") { s in
            if let after { s.doc.profiles.insert(p, at: after + 1) } else { s.doc.profiles.append(p) }
        }
        editor.sidebar = .profile(p.uid)
        editor.slot = .key(0)
        dismiss()
    }

    // MARK: Loading apps

    private func load() async {
        running = AppInfo.runningApps.compactMap { r in
            guard let id = r.bundleIdentifier else { return nil }
            return InstalledApp(id: id, name: r.localizedName ?? id, path: r.bundleURL?.path ?? "")
        }
        if let pre = editor.newProfileApp {
            editor.newProfileApp = nil
            app = pre
            step = 1
            preselectTemplate()
        }
        if app == nil { app = "" }
        installed = await Task.detached(priority: .userInitiated) { Self.scanInstalled() }.value
    }

    nonisolated static func scanInstalled() -> [InstalledApp] {
        let fm = FileManager.default
        var dirs = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities"]
        dirs.append((NSHomeDirectory() as NSString).appendingPathComponent("Applications"))
        var seen = Set<String>()
        var out: [InstalledApp] = []
        func add(_ path: String) {
            let plist = (path as NSString).appendingPathComponent("Contents/Info.plist")
            guard let info = NSDictionary(contentsOfFile: plist),
                  let id = info["CFBundleIdentifier"] as? String, !seen.contains(id) else { return }
            if (info["LSUIElement"] as? Bool) == true || (info["LSBackgroundOnly"] as? Bool) == true { return }
            seen.insert(id)
            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
                ?? ((path as NSString).lastPathComponent as NSString).deletingPathExtension
            out.append(InstalledApp(id: id, name: name, path: path))
        }
        for d in dirs {
            guard let items = try? fm.contentsOfDirectory(atPath: d) else { continue }
            for it in items {
                let p = (d as NSString).appendingPathComponent(it)
                if it.hasSuffix(".app") { add(p); continue }
                // One level of folders ("Adobe Premiere Pro 2025/…app").
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: p, isDirectory: &isDir), isDir.boolValue, it != "Utilities",
                   let sub = try? fm.contentsOfDirectory(atPath: p) {
                    for s in sub where s.hasSuffix(".app") { add((p as NSString).appendingPathComponent(s)) }
                }
            }
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}
