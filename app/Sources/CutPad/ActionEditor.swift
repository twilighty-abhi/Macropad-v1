// Reusable editor for one Action. Emits Form rows (use inside a Form section or VStack).
// The type picker speaks plain language ("Press keys", "Open app", "Open website"…); "Open
// app" / "Open website" / "Run Shortcut" / "Meeting" are host actions shown as first-class
// choices. Raw / rare options sit in an "Advanced" disclosure.
import AppKit
import CutPadSystem
import SwiftUI

/// What the user picks in the type menu. Several map onto one Action case (`.host`).
enum ActionChoice: String, CaseIterable, Identifiable {
    case none, keys, media, openApp, openURL, text, shortcut, shell, meeting, profile, multi
    case shuttle, applescript, otherHost, unknown
    var id: String { rawValue }

    static let common: [ActionChoice] = [.keys, .media, .openApp, .openURL, .text, .shortcut, .shell, .meeting, .profile, .multi]
    static let more: [ActionChoice] = [.shuttle, .applescript, .otherHost]

    static let meetingHosts = ["mic_toggle", "mic_mute", "mic_unmute", "meeting_cam", "meeting_hand", "meeting_leave", "meeting_screenshot"]

    init(_ a: Action) {
        switch a {
        case .none: self = .none
        case .keys: self = .keys
        case .media: self = .media
        case .text: self = .text
        case .shuttle: self = .shuttle
        case .profile: self = .profile
        case .multi: self = .multi
        case .unknown: self = .unknown
        case .host(let h, _):
            switch h {
            case "open_app": self = .openApp
            case "open_url": self = .openURL
            case "shortcut": self = .shortcut
            case "shell": self = .shell
            case "applescript": self = .applescript
            default: self = Self.meetingHosts.contains(h) ? .meeting : .otherHost
            }
        }
    }

    var title: String {
        switch self {
        case .none: return "Nothing"
        case .keys: return "Press keys"
        case .media: return "Media key"
        case .openApp: return "Open app"
        case .openURL: return "Open website"
        case .text: return "Type text"
        case .shortcut: return "Run Shortcut"
        case .shell: return "Run shell command"
        case .meeting: return "Meeting"
        case .profile: return "Switch profile"
        case .multi: return "Several steps"
        case .shuttle: return "Shuttle (J/K/L)"
        case .applescript: return "Run AppleScript"
        case .otherHost: return "Other Mac action"
        case .unknown: return "Unknown (kept as-is)"
        }
    }

    var symbol: String {
        switch self {
        case .none: return "circle.dashed"
        case .keys: return "keyboard"
        case .media: return "playpause.fill"
        case .openApp: return "app.badge"
        case .openURL: return "globe"
        case .text: return "character.cursor.ibeam"
        case .shortcut: return "bolt.horizontal.fill"
        case .shell: return "terminal"
        case .meeting: return "video.fill"
        case .profile: return "square.stack"
        case .multi: return "list.number"
        case .shuttle: return "forward.fill"
        case .applescript: return "applescript"
        case .otherHost: return "macwindow"
        case .unknown: return "questionmark.square.dashed"
        }
    }

    var defaultAction: Action {
        switch self {
        case .none, .unknown: return .none
        case .keys: return .keys([])
        case .media: return .media("PLAY_PAUSE")
        case .openApp: return .host("open_app", arg: "")
        case .openURL: return .host("open_url", arg: "https://")
        case .text: return .text("")
        case .shortcut: return .host("shortcut", arg: "")
        case .shell: return .host("shell", arg: "")
        case .meeting: return .host("mic_toggle", arg: nil)
        case .profile: return .profile("next")
        case .multi: return .multi([.keys([])], delayMs: 40)
        case .shuttle: return .shuttle(1)
        case .applescript: return .host("applescript", arg: "")
        case .otherHost: return .host("", arg: nil)
        }
    }
}

struct ActionEditor: View {
    @Binding var action: Action
    var title: String = "Action"
    @EnvironmentObject var store: ProfileStore
    /// false hides the "Advanced" (raw JSON) disclosure, e.g. for the steps of a multi action.
    var showsAdvanced: Bool = true
    @State private var recordNow = false

    init(action: Binding<Action>, title: String = "Action", showsAdvanced: Bool = true) {
        _action = action
        self.title = title
        self.showsAdvanced = showsAdvanced
    }

    private var choice: ActionChoice { ActionChoice(action) }

    var body: some View {
        Picker(title, selection: choiceBinding) {
            Label(ActionChoice.none.title, systemImage: ActionChoice.none.symbol).tag(ActionChoice.none)
            Divider()
            ForEach(ActionChoice.common) { c in Label(c.title, systemImage: c.symbol).tag(c) }
            Divider()
            ForEach(ActionChoice.more) { c in Label(c.title, systemImage: c.symbol).tag(c) }
            if choice == .unknown { Label(ActionChoice.unknown.title, systemImage: ActionChoice.unknown.symbol).tag(ActionChoice.unknown) }
        }
        detail
    }

    private var choiceBinding: Binding<ActionChoice> {
        Binding(get: { choice }, set: { c in
            guard c != choice, c != .unknown else { return }
            action = c.defaultAction
            if c == .keys { recordNow = true }
        })
    }

    private var hostArg: Binding<String> {
        Binding(get: { if case .host(_, let a) = action { return a ?? "" }; return "" },
                set: { if case .host(let h, _) = action { action = .host(h, arg: $0) } })
    }

    @ViewBuilder private var detail: some View {
        switch action {
        case .none:
            EmptyView()
        case .keys(let k):
            let keys = Binding(get: { k }, set: { action = .keys($0) })
            LabeledContent("Keys") { ActionKeyRecorder(keys: keys, startNow: $recordNow) }
            DisclosureGroup("Edit keys by hand") {
                ShortcutEditor(keys: keys, showsRecorder: false)
                Text("Use this for shortcuts macOS grabs before CutPad sees them (⌘Space, ⌘Tab, ⇧⌘4…).")
                    .font(.caption).foregroundStyle(.secondary)
            }
        case .media(let code):
            Picker("Media key", selection: Binding(get: { code }, set: { action = .media($0) })) {
                ForEach(withCurrent(KeyNames.mediaCodes, code), id: \.self) { c in
                    Label(mediaTitle(c), systemImage: mediaSymbol(c)).tag(c)
                }
            }
        case .text(let t):
            LabeledContent("Text") {
                TextField("Text to type", text: Binding(get: { t }, set: { action = .text($0) }), axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            }
            if t.unicodeScalars.contains(where: { !$0.isASCII }) {
                Text("The pad types US-layout ASCII only.").font(.caption).foregroundStyle(.orange)
            }
        case .shuttle(let step):
            Picker("Shuttle", selection: Binding(get: { max(-1, min(1, step)) }, set: { action = .shuttle($0) })) {
                Label("Reverse (J)", systemImage: "backward.fill").tag(-1)
                Label("Stop (K)", systemImage: "stop.fill").tag(0)
                Label("Forward (L)", systemImage: "forward.fill").tag(1)
            }
            .pickerStyle(.segmented)
        case .profile(let to):
            Picker("Switch to", selection: Binding(get: { to }, set: { action = .profile($0) })) {
                Text("Next profile").tag("next")
                Text("Previous profile").tag("prev")
                Divider()
                ForEach(withCurrent(store.doc.profiles.map(\.id), to == "next" || to == "prev" ? nil : to), id: \.self) { id in
                    Text(store.profile(id: id).map { "\($0.name) (\(id))" } ?? "\(id) (missing)").tag(id)
                }
            }
        case .multi(let steps, let delay):
            MultiStepEditor(steps: Binding(get: { steps }, set: { action = .multi($0, delayMs: delay) }),
                            delayMs: Binding(get: { delay }, set: { action = .multi(steps, delayMs: $0) }))
        case .host(let name, let arg):
            hostDetail(name, arg)
        case .unknown(let raw):
            LabeledContent("Unknown type") {
                Text(ProfileCoding.compactAction(.unknown(raw))).font(.caption.monospaced()).textSelection(.enabled)
            }
        }
        if showsAdvanced && !action.isNone {
            DisclosureGroup("Advanced") {
                ActionRawEditor(action: $action)
            }
        }
    }

    @ViewBuilder private func hostDetail(_ name: String, _ arg: String?) -> some View {
        switch ActionChoice(action) {
        case .openApp:
            LabeledContent("App") { ActionAppPicker(arg: hostArg) }
        case .openURL:
            ActionURLField(url: hostArg)
        case .shortcut:
            LabeledContent("Shortcut") { ActionShortcutPicker(name: hostArg) }
        case .shell:
            LabeledContent("Command") {
                TextField("say hello", text: hostArg, axis: .vertical)
                    .lineLimit(1...6).font(.body.monospaced()).textFieldStyle(.roundedBorder).labelsHidden()
            }
            Text("Runs on the Mac with /bin/zsh -lc (30 s limit).").font(.caption).foregroundStyle(.secondary)
        case .applescript:
            LabeledContent("Script") {
                TextField("tell application \"Music\" to play", text: hostArg, axis: .vertical)
                    .lineLimit(2...8).font(.body.monospaced()).textFieldStyle(.roundedBorder).labelsHidden()
            }
        case .meeting:
            Picker("Meeting action", selection: Binding(get: { name }, set: { action = .host($0, arg: nil) })) {
                ForEach(ActionChoice.meetingHosts, id: \.self) { h in
                    Label(meetingTitle(h), systemImage: meetingSymbol(h)).tag(h)
                }
            }
            Text(name.hasPrefix("mic_")
                 ? "Controls the browser call when the CutPad extension sees one, otherwise the Mac's microphone."
                 : name == "meeting_screenshot" ? "Saves just the meeting window to the Desktop."
                 : "Works in Google Meet / Zoom in the browser via the CutPad extension.")
                .font(.caption).foregroundStyle(.secondary)
        default:
            HostActionEditor(name: Binding(get: { name }, set: { action = .host($0, arg: arg) }),
                             arg: Binding(get: { arg }, set: { action = .host(name, arg: $0) }))
        }
    }

    private func withCurrent(_ list: [String], _ current: String?) -> [String] {
        guard let c = current, !c.isEmpty, !list.contains(c) else { return list }
        return list + [c]
    }
}

func mediaTitle(_ code: String) -> String {
    switch code {
    case "PLAY_PAUSE": return "Play / Pause"
    case "SCAN_NEXT_TRACK": return "Next Track"
    case "SCAN_PREVIOUS_TRACK": return "Previous Track"
    case "STOP": return "Stop"
    case "MUTE": return "Mute"
    case "VOLUME_INCREMENT": return "Volume Up"
    case "VOLUME_DECREMENT": return "Volume Down"
    case "BRIGHTNESS_INCREMENT": return "Brightness Up"
    case "BRIGHTNESS_DECREMENT": return "Brightness Down"
    default: return code
    }
}

func mediaSymbol(_ code: String) -> String {
    switch code {
    case "PLAY_PAUSE": return "playpause.fill"
    case "SCAN_NEXT_TRACK": return "forward.end.fill"
    case "SCAN_PREVIOUS_TRACK": return "backward.end.fill"
    case "STOP": return "stop.fill"
    case "MUTE": return "speaker.slash.fill"
    case "VOLUME_INCREMENT": return "speaker.wave.3.fill"
    case "VOLUME_DECREMENT": return "speaker.wave.1.fill"
    case "BRIGHTNESS_INCREMENT": return "sun.max.fill"
    case "BRIGHTNESS_DECREMENT": return "sun.min.fill"
    default: return "questionmark"
    }
}

func meetingTitle(_ h: String) -> String {
    switch h {
    case "mic_toggle": return "Mic on / off"
    case "mic_mute": return "Mute mic"
    case "mic_unmute": return "Unmute mic"
    case "meeting_cam": return "Camera on / off"
    case "meeting_hand": return "Raise / lower hand"
    case "meeting_leave": return "Leave call"
    case "meeting_screenshot": return "Screenshot meeting window"
    default: return h
    }
}

func meetingSymbol(_ h: String) -> String {
    switch h {
    case "mic_toggle", "mic_unmute": return "mic.fill"
    case "mic_mute": return "mic.slash.fill"
    case "meeting_cam": return "video.fill"
    case "meeting_hand": return "hand.raised.fill"
    case "meeting_leave": return "phone.down.fill"
    case "meeting_screenshot": return "camera.fill"
    default: return "macwindow"
    }
}

/// One-line summary of an action for key caps and lists.
func actionSummary(_ a: Action?) -> String {
    guard let a else { return "—" }
    switch a {
    case .none: return "—"
    case .keys(let k): return k.isEmpty ? "(no keys)" : KeyNames.chordString(k)
    case .media(let c): return mediaTitle(c)
    case .text(let t): return "“\(t)”"
    case .shuttle(let s): return s < 0 ? "◀◀ J" : (s > 0 ? "L ▶▶" : "■ K")
    case .profile(let to): return to == "next" ? "Next profile" : (to == "prev" ? "Prev profile" : "→ \(to)")
    case .multi(let s, _): return "\(s.count) steps"
    case .host("open_app", let arg?) where !arg.isEmpty: return "Open \(LibraryApps.displayName(for: arg))"
    case .host(let h, let arg):
        let t = HostActionRunner.catalog.first { $0.id == h }?.title ?? h
        if let arg, !arg.isEmpty { return "\(t): \(arg)" }
        return t
    case .unknown: return "?"
    }
}

// MARK: - Shortcut

struct ShortcutEditor: View {
    @Binding var keys: [String]
    var showsRecorder: Bool = true

    static let aliases = ["GUI": "CMD", "COMMAND": "CMD", "ALT": "OPT", "OPTION": "OPT", "CONTROL": "CTRL"]
    static let modSymbols = ["CTRL": "⌃", "OPT": "⌥", "SHIFT": "⇧", "CMD": "⌘"]

    private func canonical(_ k: String) -> String { Self.aliases[k] ?? k }
    private var mods: Set<String> {
        Set(keys.map(canonical).filter { KeyNames.modifierNames.contains($0) })
    }
    private var nonMods: [String] {
        keys.filter { !KeyNames.modifierNames.contains(canonical($0)) }
    }
    private func rebuild(mods m: Set<String>, nonMods n: [String]) {
        keys = KeyNames.modifierNames.filter { m.contains($0) } + n
    }

    var body: some View {
        if showsRecorder {
            LabeledContent("Shortcut") { ActionKeyRecorder(keys: $keys) }
        }
        LabeledContent("Modifiers") {
            HStack(spacing: 4) {
                ForEach(KeyNames.modifierNames, id: \.self) { m in
                    Toggle(isOn: Binding(get: { mods.contains(m) }, set: { on in
                        var s = mods; if on { s.insert(m) } else { s.remove(m) }
                        rebuild(mods: s, nonMods: nonMods)
                    })) {
                        Text(Self.modSymbols[m] ?? m).frame(minWidth: 18)
                    }
                    .toggleStyle(.button)
                    .help(m)
                }
            }
        }
        Picker("Key", selection: Binding(get: { nonMods.first ?? "" }, set: { k in
            var n = nonMods
            if k.isEmpty { if !n.isEmpty { n.removeFirst() } } else if n.isEmpty { n = [k] } else { n[0] = k }
            rebuild(mods: mods, nonMods: n)
        })) {
            Text("None").tag("")
            ForEach(keyList, id: \.self) { k in
                Text(label(for: k)).tag(k)
            }
        }
        if nonMods.count > 1 {
            Text("Also presses: \(nonMods.dropFirst().joined(separator: " "))").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var keyList: [String] {
        var l = KeyNames.allKeyNames
        for k in nonMods where !l.contains(k) { l.append(k) }
        return l
    }
    private func label(for k: String) -> String {
        let s = KeyNames.symbol(for: k)
        return s == k ? k : "\(s)   \(k)"
    }
}

// MARK: - Host

/// Raw host-action editor (any catalog action + its argument). Used for "Other Mac action".
struct HostActionEditor: View {
    @Binding var name: String
    @Binding var arg: String?

    private var catalog: [(id: String, title: String, needsArg: Bool, argHint: String)] { HostActionRunner.catalog }
    private var entry: (id: String, title: String, needsArg: Bool, argHint: String)? { catalog.first { $0.id == name } }

    var body: some View {
        Picker("Mac action", selection: $name) {
            if entry == nil { Text(name.isEmpty ? "Choose…" : name).tag(name) }
            ForEach(catalog, id: \.id) { c in Text(c.title).tag(c.id) }
        }
        if entry?.needsArg ?? (catalog.isEmpty || entry == nil) {
            LabeledContent(entry?.argHint.isEmpty == false ? entry!.argHint : "Value") {
                TextField(entry?.argHint ?? "Argument", text: Binding(get: { arg ?? "" }, set: { arg = $0 }), axis: .vertical)
                    .lineLimit(name == "applescript" || name == "shell" ? 1...8 : 1...2)
                    .font(name == "applescript" || name == "shell" ? .body.monospaced() : .body)
                    .textFieldStyle(.roundedBorder)
                    .labelsHidden()
            }
        }
        if name == "open_app" {
            LabeledContent("App") { ActionAppPicker(arg: Binding(get: { arg ?? "" }, set: { arg = $0 })) }
        }
    }
}

// MARK: - Multi-step

struct MultiStepEditor: View {
    @Binding var steps: [Action]
    @Binding var delayMs: Int?

    var body: some View {
        ForEach(steps.indices, id: \.self) { i in
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    AnyView(ActionEditor(action: Binding(get: { i < steps.count ? steps[i] : .none },
                                                         set: { if i < steps.count { steps[i] = $0 } }),
                                         title: "Step \(i + 1)", showsAdvanced: false))
                }
                .padding(4)
            } label: {
                HStack {
                    Text("Step \(i + 1)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Button { move(i, -1) } label: { Image(systemName: "chevron.up") }.disabled(i == 0).help("Move up")
                    Button { move(i, 1) } label: { Image(systemName: "chevron.down") }.disabled(i == steps.count - 1).help("Move down")
                    Button(role: .destructive) { steps.remove(at: i) } label: { Image(systemName: "trash") }.help("Remove step")
                }
                .buttonStyle(.borderless)
                .controlSize(.small)
            }
        }
        HStack {
            Button {
                steps.append(.keys([]))
            } label: { Label("Add Step", systemImage: "plus") }
            Spacer()
            Text("Pause").foregroundStyle(.secondary)
            TextField("ms", value: Binding(get: { delayMs ?? 40 }, set: { delayMs = max(0, $0) }), format: .number)
                .labelsHidden().frame(width: 54).textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
            Text("ms").foregroundStyle(.secondary)
        }
    }

    private func move(_ i: Int, _ d: Int) {
        let j = i + d
        guard steps.indices.contains(i), steps.indices.contains(j) else { return }
        steps.swapAt(i, j)
    }
}

// MARK: - Raw JSON

/// Advanced: the action as JSON, editable.
struct ActionRawEditor: View {
    @Binding var action: Action
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        TextField("JSON", text: $text, axis: .vertical)
            .lineLimit(1...8)
            .font(.caption.monospaced())
            .textFieldStyle(.roundedBorder)
            .onAppear { text = ProfileCoding.compactAction(action) }
            .onChange(of: action) { _, a in text = ProfileCoding.compactAction(a); error = nil }
            .onSubmit(apply)
        HStack {
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            Spacer()
            Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(ProfileCoding.compactAction(action), forType: .string)
            }
            Button("Apply JSON", action: apply).disabled(text == ProfileCoding.compactAction(action))
        }
        .controlSize(.small)
    }

    private func apply() {
        do { action = try JSONDecoder().decode(Action.self, from: Data(text.utf8)); error = nil }
        catch { self.error = "Not a valid action" }
    }
}
