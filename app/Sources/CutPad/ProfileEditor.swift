// The centre of the editor window: the big pad on top, the selected slot's settings below.
// Also the profile's own settings (name, id, colour, apps, on-enter) shown when the OLED is
// clicked.
import AppKit
import CutPadSystem
import SwiftUI

struct ProfileEditor: View {
    let uid: UUID
    @ObservedObject var editor: EditorModel
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var store: ProfileStore
    @EnvironmentObject var link: DeviceLink

    var body: some View {
        if let profile = store.doc.profiles.first(where: { $0.uid == uid }) {
            content(profile)
        } else {
            ContentUnavailableView("No Profile", systemImage: "square.stack")
        }
    }

    @ViewBuilder
    private func content(_ profile: Profile) -> some View {
        let live = link.connected && link.currentProfileId == profile.id
        let issues = store.issues.filter { $0.profileUID == uid }
        GeometryReader { g in
            let padArea = CGSize(width: g.size.width - 48,
                                 height: max(250, min(g.size.height * 0.58, 500)) - 60)
            let metrics = PadMetrics.fitting(padArea)
            VStack(spacing: 0) {
                VStack(spacing: 10) {
                    EditorPad(profile: profile, editor: editor, input: link.live, flash: editor.flash,
                              overrides: model.bindValues(for: profile), live: live,
                              pinned: live && link.pinnedId == profile.id,
                              issueSlots: Set(issues.compactMap(\.slot)), metrics: metrics)
                    statusLine(profile, live: live, issues: issues)
                }
                .padding(.top, 18)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity)
                .background(
                    LinearGradient(colors: [Color(nsColor: .windowBackgroundColor), Color(nsColor: .underPageBackgroundColor)],
                                   startPoint: .top, endPoint: .bottom)
                )
                Divider()
                SlotHeader(profile: profile, editor: editor)
                Divider()
                settings(profile)
                    .frame(maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder private func settings(_ profile: Profile) -> some View {
        switch editor.slot {
        case .key(let i):
            KeySettings(profile: profile, index: i, editor: editor).id("key\(i)")
        case .knob:
            KnobSettings(profile: profile, editor: editor)
        case nil:
            ProfileSettings(profile: profile, editor: editor)
        }
    }

    @ViewBuilder private func statusLine(_ p: Profile, live: Bool, issues: [Issue]) -> some View {
        HStack(spacing: 12) {
            if !p.enabled {
                Label("Off – not on pad", systemImage: "circle.slash").foregroundStyle(.secondary)
                Button("Turn On") { editor.edit(p.uid, "Turn On Profile") { $0.enabled = true } }.controlSize(.small)
            } else if live {
                Label("Showing on the pad", systemImage: "dot.radiowaves.left.and.right").foregroundStyle(.green)
            } else if link.connected {
                Label("Pad is on \(link.currentProfileName ?? "another profile")", systemImage: "dial.medium")
                    .foregroundStyle(.secondary)
                Button("Show on Pad") { link.selectProfile(p.id) }.controlSize(.small)
            } else {
                Label("Pad not connected", systemImage: "dial.medium").foregroundStyle(.secondary)
            }
            if let first = issues.first {
                Button {
                    if let s = first.slot { editor.slot = s }
                } label: {
                    Label(issues.count == 1 ? first.message : "\(issues.count) problems: \(first.message)",
                          systemImage: first.severity == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                        .lineLimit(1)
                        .foregroundStyle(first.severity == .error ? .red : .orange)
                }
                .buttonStyle(.plain)
                .help(issues.map(\.message).joined(separator: "\n"))
            }
        }
        .font(.callout)
        .frame(maxWidth: 560)
    }
}

// MARK: - Profile settings

struct ProfileSettings: View {
    let profile: Profile
    @ObservedObject var editor: EditorModel

    private func bind<T>(_ field: String, _ kp: WritableKeyPath<Profile, T>, _ name: String) -> Binding<T> {
        Binding(get: { profile[keyPath: kp] }, set: { v in
            editor.edit(profile.uid, name, coalesce: "p.\(field)") { $0[keyPath: kp] = v }
        })
    }

    static let palette = ["#00C8FF", "#0028FF", "#8000FF", "#FF00C0", "#FF2000", "#FF8000", "#FFD000", "#00FF40", "#FFFFFF"]

    var body: some View {
        Form {
            Section {
                OLEDLabelField(title: "Name", text: bind("name", \.name, "Rename Profile"), limit: Limits.profileName, uppercase: true)
                ProfileIdField(uid: profile.uid, id: profile.id, editor: editor)
                LabeledContent("Light colour") {
                    HStack(spacing: 6) {
                        ForEach(Self.palette, id: \.self) { hex in
                            Button { bind("color", \.color, "Change Colour").wrappedValue = hex } label: {
                                Circle().fill(Color(hex: hex)).frame(width: 16, height: 16)
                                    .overlay(Circle().strokeBorder(profile.color.uppercased() == hex ? Color.primary : Color.black.opacity(0.2),
                                                                   lineWidth: profile.color.uppercased() == hex ? 2 : 1).padding(-2))
                            }
                            .buttonStyle(.plain)
                        }
                        ColorPicker("Colour", selection: Binding(get: { Color(hex: profile.color) },
                                                                 set: { bind("color", \.color, "Change Colour").wrappedValue = $0.hexString }),
                                    supportsOpacity: false)
                            .labelsHidden()
                    }
                }
            }
            Section {
                Toggle("Send to pad", isOn: Binding(get: { profile.enabled }, set: { on in
                    editor.edit(profile.uid, on ? "Turn On Profile" : "Turn Off Profile") { $0.enabled = on }
                }))
                Picker("Knob picker", selection: bind("picker", \.picker, "Change Knob Picker")) {
                    Text("Automatic").tag("auto")
                    Text("Always").tag("always")
                    Text("Only in its apps").tag("app")
                    Text("Never").tag("never")
                }
            } header: {
                Text("On the Pad")
            } footer: {
                Text(pickerFooter).font(.caption).foregroundStyle(.secondary)
            }
            AppsSection(apps: bind("apps", \.apps, "Change Apps"))
            Section {
                Toggle("Run an action when picked by hand", isOn: Binding(
                    get: { profile.onEnter != nil },
                    set: { on in editor.edit(profile.uid, "Change On Enter") { $0.onEnter = on ? ($0.onEnter ?? .keys([])) : nil } }))
                if profile.onEnter != nil {
                    ActionEditor(action: Binding.unwrap(bind("onEnter", \.onEnter, "Change On Enter"), default: .none), title: "On enter")
                }
            } header: {
                Text("On Enter")
            } footer: {
                Text("Runs only when you choose this profile with the knob and the frontmost app matches its apps (e.g. jump to Resolve's Edit page).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var pickerFooter: String {
        let onOff = profile.enabled
            ? "Off keeps the profile on this Mac only; the pad gets just the profiles that are on."
            : "Off: kept on this Mac only, not sent to the pad. Turn it on to use it on the pad."
        let rule: String
        switch profile.picker {
        case "always": rule = "The knob picker (hold the knob and turn) always lists it."
        case "app": rule = "The knob picker lists it only while one of its apps is in front."
        case "never": rule = "The knob picker never lists it; apps, meetings and profile actions can still switch to it."
        default:
            rule = "Automatic: " + (profile.apps.isEmpty
                ? "no apps, so the knob picker always lists it."
                : "the knob picker lists it only while one of its apps is in front.")
        }
        return onOff + " " + rule + " With Pad settings › Knob profile picker set to All profiles, every profile on the pad is listed."
    }
}

/// Edits the profile id; commits (and rewrites references) on Return or focus loss.
struct ProfileIdField: View {
    let uid: UUID
    let id: String
    @ObservedObject var editor: EditorModel
    @EnvironmentObject var store: ProfileStore
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        LabeledContent("ID") {
            HStack {
                TextField("id", text: $draft)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .focused($focused)
                    .onSubmit(commit)
                    .onChange(of: focused) { _, f in if !f { commit() } }
                if !Validator.isValidId(draft) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .help("a–z, 0–9 and - only, up to 24 characters")
                } else if draft != id && store.doc.profiles.contains(where: { $0.id == draft && $0.uid != uid }) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help("Already used")
                }
            }
        }
        .onAppear { draft = id }
        .onChange(of: id) { _, new in if !focused { draft = new } }
        .help("Used by PROFILE/PIN, profile actions and meeting settings. References are updated when you rename.")
    }

    private func commit() {
        let clean = draft.lowercased().trimmingCharacters(in: .whitespaces)
        guard clean != id, Validator.isValidId(clean),
              !store.doc.profiles.contains(where: { $0.id == clean && $0.uid != uid }) else {
            if !Validator.isValidId(clean) || store.doc.profiles.contains(where: { $0.id == clean && $0.uid != uid }) { draft = id }
            return
        }
        editor.editDoc("Change Profile ID") { $0.rename(uid: uid, to: clean) }
        draft = clean
    }
}

struct AppsSection: View {
    @Binding var apps: [String]
    @State private var manual = ""

    var body: some View {
        Section {
            if apps.isEmpty {
                Text("No apps: this profile is used when picked by hand, pinned for a meeting, or as the fallback.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(apps, id: \.self) { id in
                HStack(spacing: 10) {
                    AppIcon(bundleId: id, size: 22)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(AppInfo.name(for: id))
                        Text(id).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { apps.removeAll { $0 == id } } label: { Image(systemName: "minus.circle.fill") }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Remove")
                }
            }
            HStack {
                Menu {
                    Section("Running Apps") {
                        ForEach(AppInfo.runningApps, id: \.processIdentifier) { app in
                            Button {
                                add(app.bundleIdentifier)
                            } label: {
                                if let id = app.bundleIdentifier {
                                    Image(nsImage: AppInfo.icon(for: id, points: 16))
                                }
                                Text(app.localizedName ?? app.bundleIdentifier ?? "?")
                            }
                        }
                    }
                    Divider()
                    Button("Choose App…") { add(AppInfo.chooseApp()) }
                } label: {
                    Label("Add App", systemImage: "plus")
                }
                .fixedSize()
                Spacer()
                TextField("or bundle ID prefix", text: $manual)
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                    .frame(maxWidth: 240)
                    .onSubmit { add(manual); manual = "" }
            }
        } header: {
            Text("Apps")
        } footer: {
            Text("The pad switches to this profile when one of these apps is frontmost (bundle-ID prefix match).")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func add(_ id: String?) {
        guard let id = id?.trimmingCharacters(in: .whitespaces), !id.isEmpty, !apps.contains(id) else { return }
        apps.append(id)
    }
}
