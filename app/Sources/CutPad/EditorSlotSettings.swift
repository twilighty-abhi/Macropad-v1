// Settings for the selected slot, shown under the pad: key (label, action, advanced) or knob
// (preset, turn, press). Every change goes through EditorModel so it is undoable.
import AppKit
import CutPadSystem
import SwiftUI

// MARK: - OLED-style label field

/// The text as the pad's OLED draws it: white monospaced on black, cut at `limit`.
struct OLEDChip: View {
    let text: String
    let limit: Int
    var body: some View {
        let shown = String(text.prefix(limit))
        Text(shown.isEmpty ? " " : shown)
            .font(.system(size: 13, weight: .bold, design: .monospaced))
            .foregroundStyle(.white)
            .frame(width: CGFloat(limit) * 8.2 + 14, height: 22)
            .background(RoundedRectangle(cornerRadius: 4).fill(Color.black))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.12)))
            .help("As shown on the pad")
    }
}

struct OLEDLabelField: View {
    let title: String
    @Binding var text: String
    let limit: Int
    var uppercase = false
    var prompt: String? = nil

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                OLEDChip(text: text.isEmpty ? (prompt ?? "") : text, limit: limit)
                    .opacity(text.isEmpty ? 0.45 : 1)
                TextField(title, text: Binding(get: { text }, set: { text = uppercase ? $0.uppercased() : $0 }),
                          prompt: prompt.map { Text($0) })
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .font(.body.monospaced())
                Text("\(text.count)/\(limit)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(text.count > limit ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .frame(minWidth: 30, alignment: .trailing)
                    .help(text.count > limit ? "Too long: the pad shows at most \(limit) characters" : "\(limit - text.count) characters left")
            }
        }
    }
}

struct AdvancedLabel: View {
    let summary: String
    var body: some View {
        HStack {
            Text("Advanced")
            Spacer()
            Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
    }
}

// MARK: - Header

struct SlotHeader: View {
    let profile: Profile
    @ObservedObject var editor: EditorModel

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: 30, height: 30)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.18)))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let s = editor.slot {
                Button { editor.test(s, in: profile) } label: { Label("Test", systemImage: "play.fill") }
                    .help("Shows the key firing on the mockup (sends nothing)")
                Menu {
                    switch s {
                    case .key(let i):
                        let k = i < profile.keys.count ? profile.keys[i] : Key()
                        Button("Copy Key") { editor.copy(k) }
                        Button("Paste Key") { editor.paste(into: i, uid: profile.uid) }
                        Button("Clear Key") { editor.setKey(profile.uid, i, Key(), "Clear Key") }
                    case .knob:
                        Button("Copy Knob") { editor.copy(profile.knob) }
                        Button("Paste Knob") { editor.pasteKnob(uid: profile.uid) }
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var icon: some View {
        switch editor.slot {
        case .key(let i):
            if let g = ActionGlyph.of(i < profile.keys.count ? profile.keys[i].tap : .none) {
                ActionGlyphView(glyph: g, size: 14)
            } else {
                Text("B\(i + 1)").font(.system(size: 11, weight: .bold, design: .rounded))
            }
        case .knob: Image(systemName: "dial.medium.fill").font(.system(size: 15))
        case nil: Image(systemName: "square.grid.3x2.fill").font(.system(size: 14)).foregroundStyle(Color(hex: profile.color))
        }
    }

    private var title: String {
        switch editor.slot {
        case .key(let i): return "Key B\(i + 1)" + labelSuffix(i < profile.keys.count ? profile.keys[i].label : "")
        case .knob: return "Knob" + labelSuffix(profile.knob.label)
        case nil: return "Profile " + (profile.name.isEmpty ? profile.id : profile.name)
        }
    }
    private func labelSuffix(_ l: String) -> String { l.isEmpty ? "" : " · \(l)" }

    private var subtitle: String {
        switch editor.slot {
        case .key(let i):
            let k = i < profile.keys.count ? profile.keys[i] : Key()
            if k.tap.isNone && k.double == nil { return "Not set: pick an action or drop one from the library" }
            return "When pressed: " + actionSummary(k.tap) + (k.double.map { " · Double-click: " + actionSummary($0) } ?? "")
        case .knob:
            return "Turn: \(actionSummary(profile.knob.turn.left)) / \(actionSummary(profile.knob.turn.right)) · Press: \(actionSummary(profile.knob.press))"
        case nil:
            return profile.apps.isEmpty ? "Any app (picked by hand)" : profile.apps.map(AppInfo.name(for:)).joined(separator: ", ")
        }
    }
}

// MARK: - Key

struct KeySettings: View {
    let profile: Profile
    let index: Int
    @ObservedObject var editor: EditorModel
    @EnvironmentObject private var store: ProfileStore
    @AppStorage("editorAdvancedOpen") private var advancedOpen = false

    private var key: Key { index < profile.keys.count ? profile.keys[index] : Key() }

    private var doubleAction: Binding<Action> {
        let i = index
        return Binding(get: { key.double ?? .none }, set: { a in
            editor.edit(profile.uid, "Change Double-Click Action", coalesce: "k\(i).double") { p in
                while p.keys.count < 6 { p.keys.append(Key()) }
                p.keys[i].double = a
            }
        })
    }

    private var doubleOn: Binding<Bool> {
        let i = index
        return Binding(get: { key.double != nil }, set: { on in
            editor.edit(profile.uid, on ? "Add Double-Click" : "Remove Double-Click") { p in
                while p.keys.count < 6 { p.keys.append(Key()) }
                p.keys[i].double = on ? (p.keys[i].double ?? Action.none) : nil
                if !on { p.keys[i].doubleToast = "" }
            }
        })
    }

    private func bind<T>(_ field: String, _ kp: WritableKeyPath<Key, T>, _ name: String = "Change Key") -> Binding<T> {
        let i = index
        return Binding(get: { key[keyPath: kp] }, set: { v in
            editor.edit(profile.uid, name, coalesce: "k\(i).\(field)") { p in
                while p.keys.count < 6 { p.keys.append(Key()) }
                p.keys[i][keyPath: kp] = v
            }
        })
    }

    private var tap: Binding<Action> {
        let i = index
        return Binding(get: { key.tap }, set: { a in
            editor.edit(profile.uid, "Change Action", coalesce: "k\(i).tap") { p in
                while p.keys.count < 6 { p.keys.append(Key()) }
                AutoLabel.setTap(a, on: &p.keys[i])
            }
        })
    }

    private func holdBinding(_ kp: WritableKeyPath<Hold, Action>) -> Binding<Action> {
        let i = index
        return Binding(get: { key.hold?[keyPath: kp] ?? .none }, set: { v in
            editor.edit(profile.uid, "Change Hold Action", coalesce: "k\(i).hold") { p in p.padKeys(); p.keys[i].hold?[keyPath: kp] = v }
        })
    }

    var body: some View {
        Form {
            Section {
                OLEDLabelField(title: "Label", text: bind("label", \.label, "Change Label"), limit: Limits.keyLabel,
                               prompt: LabelSuggest.label(for: key.tap).isEmpty ? "B\(index + 1)" : LabelSuggest.label(for: key.tap))
                ActionEditor(action: tap, title: "When pressed", showsAdvanced: false)
            }
            Section {
                Toggle("Double-click does something else", isOn: doubleOn)
                    .disabled(key.confirm && key.double == nil)
                    .help(key.confirm ? "Not available while “Require double tap” is on: that already uses the double tap"
                                      : "Press the key twice quickly for a second action")
                if key.double != nil {
                    ActionEditor(action: doubleAction, title: "When double-clicked", showsAdvanced: false)
                    LimitedTextField(title: "Toast", text: bind("doubleToast", \.doubleToast, "Change Double-Click Toast"),
                                     limit: Limits.toast, prompt: key.effectiveDoubleToast, uppercase: true)
                        .help("Shown big on the OLED when the double click fires (empty: the label + X2)")
                }
            } header: {
                Text("Double-click")
            } footer: {
                doubleFootnote
            }
            Section {
                DisclosureGroup(isExpanded: $advancedOpen) {
                    LimitedTextField(title: "Toast", text: bind("toast", \.toast, "Change Toast"), limit: Limits.toast,
                                     prompt: key.label.isEmpty ? "same as label" : key.label)
                        .help("Shown big on the OLED for a moment when the key fires")
                    Toggle("Require double tap", isOn: bind("confirm", \.confirm))
                        .disabled(key.double != nil && !key.confirm)
                        .help(key.double != nil ? "Not available while the key has a double-click action"
                                                : "The key must be tapped twice within 1 s (e.g. Leave meeting)")
                    Picker("Live label", selection: Binding(get: { key.bind ?? "" }, set: { v in
                        editor.edit(profile.uid, "Change Live Label") { p in p.padKeys(); p.keys[index].bind = v.isEmpty ? nil : v }
                    })) {
                        Text("None").tag("")
                        Label("Mic state (MUTED / MIC ON)", systemImage: "mic").tag("mic")
                        Label("Camera (CAM ON / CAM OFF)", systemImage: "video").tag("cam")
                        Label("Speaker mute (MUTED / MUTE)", systemImage: "speaker.wave.2").tag("speaker")
                        Label("Clock (HH:MM)", systemImage: "clock").tag("clock")
                    }
                    Toggle("Hold key + turn knob to scrub", isOn: Binding(get: { key.hold != nil }, set: { on in
                        editor.edit(profile.uid, on ? "Add Hold" : "Remove Hold") { p in
                            p.padKeys()
                            p.keys[index].hold = on ? (p.keys[index].hold ?? Hold(name: String(p.keys[index].label.prefix(Limits.holdName)).uppercased())) : nil
                        }
                    }))
                    if key.hold != nil {
                        LimitedTextField(title: "Scrub name", text: Binding(get: { key.hold?.name ?? "" }, set: { v in
                            editor.edit(profile.uid, "Change Hold Name", coalesce: "k\(index).holdname") { p in p.padKeys(); p.keys[index].hold?.name = v }
                        }), limit: Limits.holdName, uppercase: true)
                        ActionEditor(action: holdBinding(\.left), title: "Hold + turn left", showsAdvanced: false)
                        ActionEditor(action: holdBinding(\.right), title: "Hold + turn right", showsAdvanced: false)
                        Text("With a hold action, the tap fires when the key is released (and only if the knob wasn't turned).")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !key.tap.isNone {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Action as JSON").font(.caption).foregroundStyle(.secondary)
                            ActionRawEditor(action: tap)
                        }
                    }
                } label: {
                    AdvancedLabel(summary: "Toast · require double tap · hold + turn · live label")
                }
            }
        }
        .formStyle(.grouped)
    }

    @ViewBuilder private var doubleFootnote: some View {
        let ms = store.doc.settings.doubleTapMs
        if key.confirm && key.double != nil {
            Label("“Require double tap” is also on (Advanced). Both use the double tap, so turn one off.",
                  systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.orange)
        } else if key.confirm {
            Text("This key uses “Require double tap” (Advanced), which already takes the double tap.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            Text("Only keys with a double-click action wait: a single click on this key fires \(ms) ms after you let go, in case a second click follows. Other keys stay instant. Change the timing in Settings → Double-click speed.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Knob

struct KnobSettings: View {
    let profile: Profile
    @ObservedObject var editor: EditorModel
    @ObservedObject private var catalog = PresetCatalog.shared
    @EnvironmentObject private var store: ProfileStore
    @AppStorage("editorKnobAdvancedOpen") private var advancedOpen = false

    private var knob: Knob { profile.knob }

    private func bind<T>(_ field: String, _ kp: WritableKeyPath<Knob, T>, _ name: String = "Change Knob") -> Binding<T> {
        Binding(get: { knob[keyPath: kp] }, set: { v in
            editor.edit(profile.uid, name, coalesce: "knob.\(field)") { p in p.knob[keyPath: kp] = v }
        })
    }

    private var currentPreset: KnobPreset? { catalog.knobPresets.first { $0.knob.turn == knob.turn && $0.knob.press == knob.press } }

    var body: some View {
        Form {
            Section {
                LabeledContent("Preset") {
                    Menu {
                        ForEach(catalog.knobPresets) { kp in
                            Button { editor.setKnob(profile.uid, kp.knob, "Apply Knob Preset") } label: {
                                Label(kp.subtitle.isEmpty ? kp.title : "\(kp.title) — \(kp.subtitle)", systemImage: kp.symbol)
                            }
                        }
                        Divider()
                        Button("Custom") {}.disabled(true)
                    } label: {
                        Label(currentPreset?.title ?? "Custom", systemImage: currentPreset?.symbol ?? "slider.horizontal.3")
                    }
                    .fixedSize()
                }
                OLEDLabelField(title: "Label", text: bind("label", \.label, "Change Label"), limit: Limits.knobLabel, uppercase: true)
            } footer: {
                Text("Pick a preset or set each movement below (that makes it Custom). You can also drop a knob preset from the library on the knob.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Turn") {
                ActionEditor(action: bind("left", \.turn.left), title: "Turn left", showsAdvanced: false)
                ActionEditor(action: bind("right", \.turn.right), title: "Turn right", showsAdvanced: false)
            }
            Section {
                ActionEditor(action: bind("press", \.press), title: "When pressed", showsAdvanced: false)
                Toggle("Double-press does something else", isOn: Binding(get: { knob.doublePress != nil }, set: { on in
                    editor.edit(profile.uid, on ? "Add Double-Press" : "Remove Double-Press") { p in
                        p.knob.doublePress = on ? (p.knob.doublePress ?? Action.none) : nil
                    }
                }))
                if knob.doublePress != nil {
                    ActionEditor(action: Binding.unwrap(bind("doublePress", \.doublePress, "Change Double-Press"), default: .none),
                                 title: "When double-pressed", showsAdvanced: false)
                }
            } footer: {
                Text(knob.doublePress == nil
                     ? "Hold the knob and turn it on the pad to choose a profile."
                     : "With a double-press, a single press fires \(store.doc.settings.doubleTapMs) ms after you let go, in case a second press follows (Settings → Double-click speed). Hold the knob and turn it on the pad to choose a profile.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                DisclosureGroup(isExpanded: $advancedOpen) {
                    Toggle("Different action when spun fast", isOn: Binding(
                        get: { knob.turn.fastLeft != nil || knob.turn.fastRight != nil },
                        set: { on in
                            editor.edit(profile.uid, "Change Fast Spin") { p in
                                p.knob.turn.fastLeft = on ? (p.knob.turn.fastLeft ?? p.knob.turn.left) : nil
                                p.knob.turn.fastRight = on ? (p.knob.turn.fastRight ?? p.knob.turn.right) : nil
                            }
                        }))
                    if knob.turn.fastLeft != nil || knob.turn.fastRight != nil {
                        ActionEditor(action: Binding.unwrap(bind("fastLeft", \.turn.fastLeft), default: .none), title: "Fast left", showsAdvanced: false)
                        ActionEditor(action: Binding.unwrap(bind("fastRight", \.turn.fastRight), default: .none), title: "Fast right", showsAdvanced: false)
                    }
                    Text("Fast spin is used when detents arrive faster than the threshold in Settings.")
                        .font(.caption).foregroundStyle(.secondary)
                } label: {
                    AdvancedLabel(summary: "Fast spin")
                }
            }
        }
        .formStyle(.grouped)
    }
}
