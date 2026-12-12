// Left column: the profiles (drag to reorder, right-click for Duplicate / Export / Reset /
// Delete), the pad's status row, and the "+" that opens the new-profile sheet.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct EditorSidebar: View {
    @ObservedObject var editor: EditorModel
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var link: DeviceLink
    @State private var confirmDelete: UUID?

    var body: some View {
        List(selection: $editor.sidebar) {
            Section("Profiles") {
                ForEach(store.doc.profiles) { p in
                    ProfileRow(profile: p,
                               live: link.connected && link.currentProfileId == p.id,
                               pinned: link.pinnedId == p.id,
                               hasError: store.issues.contains { $0.profileUID == p.uid && $0.severity == .error },
                               setEnabled: { on in setEnabled(p.uid, on) })
                        .tag(SidebarItem.profile(p.uid))
                        .contextMenu { menu(p) }
                }
                .onMove { from, to in
                    editor.editDoc("Move Profile") { $0.move(from: from, to: to) }
                }
            }
            Section("Pad") {
                DeviceSidebarRow(link: link).tag(SidebarItem.device)
            }
            Section("Settings") {
                ForEach(SettingsPage.allCases) { p in
                    Label(p.title, systemImage: p.symbol).tag(SidebarItem.settings(p))
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 4) {
                Button { editor.showNewProfile = true } label: { Image(systemName: "plus") }
                    .help("New profile…")
                Button { confirmDelete = editor.selectedUID } label: { Image(systemName: "minus") }
                    .help("Delete profile")
                    .disabled(editor.selectedUID == nil || store.doc.profiles.count <= 1)
                Spacer()
                Text("\(store.doc.enabledCount) of \(store.doc.profiles.count) on pad").font(.caption).foregroundStyle(.tertiary)
                    .help("Profiles that are on are sent to the pad; the others stay on this Mac.")
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .confirmationDialog(deleteTitle, isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let u = confirmDelete { delete(u) }
                confirmDelete = nil
            }
        } message: {
            Text("You can undo this with ⌘Z. References to it in other profiles and settings will need fixing.")
        }
    }

    private var deleteTitle: String {
        let n = confirmDelete.flatMap { u in store.doc.profiles.first { $0.uid == u } }?.name ?? "this profile"
        return "Delete \(n)?"
    }

    @ViewBuilder private func menu(_ p: Profile) -> some View {
        Button("Show on Pad") { link.selectProfile(p.id) }.disabled(!link.connected || !p.enabled)
        if p.enabled {
            Button("Disable (Keep Off Pad)") { setEnabled(p.uid, false) }
        } else {
            Button("Enable (Send to Pad)") { setEnabled(p.uid, true) }
        }
        Divider()
        Button("Duplicate") { duplicate(p.uid) }
        Button("Export…") { EditorTransfer.export(store: store, uids: [p.uid], suggestedName: p.name.isEmpty ? p.id : p.name) }
        if let def = EditorTransfer.defaultProfile(id: p.id), !def.sameContent(as: p) {
            Button("Reset to Default") {
                editor.edit(p.uid, "Reset Profile") { cur in
                    var d = def
                    d.uid = cur.uid
                    cur = d
                }
            }
        }
        Divider()
        Button("Delete…", role: .destructive) { confirmDelete = p.uid }
            .disabled(store.doc.profiles.count <= 1)
    }

    private func setEnabled(_ u: UUID, _ on: Bool) {
        editor.edit(u, on ? "Turn On Profile" : "Turn Off Profile") { $0.enabled = on }
    }

    private func duplicate(_ u: UUID) {
        var new: Profile?
        editor.editDoc("Duplicate Profile") { new = $0.duplicate(u) }
        if let new { editor.sidebar = .profile(new.uid) }
    }

    private func delete(_ u: UUID) {
        let i = store.index(of: u) ?? 0
        editor.editDoc("Delete Profile") { $0.delete(u) }
        let ps = store.doc.profiles
        if editor.selectedUID == u || editor.selectedUID == nil {
            editor.sidebar = ps.isEmpty ? .device : .profile(ps[min(i, ps.count - 1)].uid)
        }
    }
}

struct ProfileRow: View {
    let profile: Profile
    var live = false
    var pinned = false
    var hasError = false
    /// Shows the on/off checkbox at the trailing edge when set.
    var setEnabled: ((Bool) -> Void)? = nil

    var body: some View {
        HStack(spacing: 9) {
            icon
                .frame(width: 26, height: 26)
                .opacity(profile.enabled ? 1 : 0.4)
                .saturation(profile.enabled ? 1 : 0)
                .overlay(alignment: .bottomTrailing) {
                    Circle().fill(Color(hex: profile.color)).frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
                        .offset(x: 3, y: 3)
                }
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(profile.name.isEmpty ? profile.id : profile.name).fontWeight(.medium).lineLimit(1)
                    if hasError { Image(systemName: "exclamationmark.octagon.fill").foregroundStyle(.red).font(.caption) }
                }
                Text(profile.enabled ? appsLine : "Off – not on pad").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .opacity(profile.enabled ? 1 : 0.5)
            Spacer(minLength: 2)
            if pinned {
                Image(systemName: "pin.fill").font(.caption).foregroundStyle(.orange).help("Pinned (meeting)")
            } else if live {
                StatusDot(color: .green).help("The pad is showing this profile")
            }
            if let setEnabled {
                Toggle("Send to pad", isOn: Binding(get: { profile.enabled }, set: setEnabled))
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .help(profile.enabled ? "On the pad. Uncheck to keep it on this Mac only." : "Off: not on the pad. Check to send it to the pad.")
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder private var icon: some View {
        if let first = profile.apps.first, AppInfo.url(for: first) != nil {
            Image(nsImage: AppInfo.icon(for: first, points: 32)).resizable().interpolation(.high)
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color(white: 0.2))
                .overlay(Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color(hex: profile.color)))
                .padding(1)
        }
    }

    private var symbol: String {
        if profile.apps.isEmpty { return profile.id.contains("meet") || profile.id.contains("zoom") ? "video.fill" : "square.grid.3x2.fill" }
        return "app.dashed"
    }

    private var appsLine: String {
        if profile.apps.isEmpty { return "Any app · by hand" }
        let names = profile.apps.map { AppInfo.url(for: $0) != nil ? AppInfo.name(for: $0) : $0 }
        return names.joined(separator: ", ")
    }
}

/// Takes the link explicitly: sidebar rows are table-backed and hosted separately, the same
/// place a missing @EnvironmentObject crashed the app before (see SetupProfilePicker).
struct DeviceSidebarRow: View {
    @ObservedObject var link: DeviceLink
    var body: some View {
        HStack {
            Label("Pad & Sync", systemImage: "dial.medium")
            Spacer()
            StatusDot(color: link.connected ? .green : (link.portOpen ? .yellow : .secondary.opacity(0.5)))
                .help(link.connected ? "Connected" : "Not connected")
        }
    }
}

// MARK: - Import / export

@MainActor
enum EditorTransfer {
    static var openTypes: [UTType] { [UTType(filenameExtension: "cutpad") ?? .json, .json] }

    /// The bundled defaults (a few KB), read once, for "Reset to Default".
    private static var defaults: ProfilesDoc?
    static func defaultProfile(id: String) -> Profile? {
        if defaults == nil { defaults = ProfileStore.bundledDefault() }
        return defaults?.profile(id: id)
    }

    static func export(store: ProfileStore, uids: [UUID], suggestedName: String) {
        let data = store.exportData(profileUIDs: uids)
        guard !data.isEmpty else {
            let a = NSAlert()
            a.messageText = "Export isn't available yet"
            a.informativeText = "This build can't write .cutpad files."
            a.runModal()
            return
        }
        let p = NSSavePanel()
        p.allowedContentTypes = [UTType(filenameExtension: "cutpad") ?? .json]
        p.nameFieldStringValue = suggestedName.lowercased().replacingOccurrences(of: " ", with: "-") + ".cutpad"
        p.prompt = "Export"
        guard p.runModal() == .OK, let u = p.url else { return }
        do { try data.write(to: u, options: .atomic) } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Asks for a .cutpad / .json file and imports it (undoable). Returns the new profiles.
    static func importFile(editor: EditorModel) -> [UUID] {
        let p = NSOpenPanel()
        p.allowedContentTypes = openTypes
        p.allowsMultipleSelection = false
        p.prompt = "Import"
        p.message = "Choose a .cutpad file (or a profiles.json) to add its profiles."
        guard p.runModal() == .OK, let u = p.url else { return [] }
        do {
            let data = try Data(contentsOf: u)
            guard ProfileTransferUI.confirmRiskyImport(data, fileName: u.lastPathComponent) else { return [] }
            var uids: [UUID] = []
            var failure: Error?
            editor.editDoc("Import Profiles") { store in
                do { uids = try store.importData(data) } catch { failure = error }
            }
            if let failure { throw failure }
            if uids.isEmpty { editor.alert = "No profiles were imported from \(u.lastPathComponent)." }
            if let first = uids.first { editor.sidebar = .profile(first) }
            return uids
        } catch {
            editor.alert = "Couldn't import \(u.lastPathComponent): \(error.localizedDescription)"
            return []
        }
    }
}
