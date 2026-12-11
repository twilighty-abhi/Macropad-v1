// The interactive pad in the middle of the editor: click to select a key or the knob, drop
// library presets on them, drag one key onto another to swap, right-click for Copy/Paste/….
import AppKit
import SwiftUI

struct EditorPad: View {
    let profile: Profile
    @ObservedObject var editor: EditorModel
    /// Live key/knob state from the pad (only this view re-renders on `EV` lines).
    @ObservedObject var input: LiveInput
    @ObservedObject var flash: PadFlash
    var overrides: [Int: AppModel.BindValue] = [:]
    var live = false
    var pinned = false
    var issueSlots: Set<Slot> = []
    var metrics = PadMetrics()

    @State private var dropKey: Int?
    @State private var dropKnob = false

    var body: some View {
        PadBody(color: profile.color, metrics: metrics, flash: flash.led) {
            OLEDPreview(profile: profile, overrides: overrides, live: live, pinned: pinned, toast: flash.toast)
                .frame(width: metrics.oledW, height: metrics.oledH)
                .overlay {
                    if editor.slot == nil {
                        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, lineWidth: 3).padding(-4)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { editor.slot = nil }
                .help("Profile settings: name, colour, apps")
        } knob: {
            knob
        } key: { i in
            keyCap(i)
        }
    }

    private var uid: UUID { profile.uid }

    // MARK: Knob

    private var knob: some View {
        KnobCap(label: profile.knob.label, size: metrics.knob, selected: editor.slot == .knob,
                down: input.knobDown, position: input.knobPosition,
                hasIssue: issueSlots.contains(.knob), dropTarget: dropKnob, flash: flash.slots.contains(.knob))
            .onTapGesture { editor.slot = .knob }
            .dropDestination(for: String.self) { items, _ in
                editor.drop(items, on: .knob, uid: uid)
            } isTargeted: { dropKnob = $0 }
            .contextMenu {
                Button("Copy Knob") { editor.copy(profile.knob) }
                Button("Paste Knob") { editor.pasteKnob(uid: uid) }
                Menu("Knob Preset") {
                    ForEach(PresetCatalog.shared.knobPresets) { kp in
                        Button { editor.setKnob(uid, kp.knob) } label: { Label(kp.title, systemImage: kp.symbol) }
                    }
                }
                Divider()
                Button("Test") { editor.test(.knob, in: profile) }
            }
            .help("Knob: click to edit turn and press. Drop a knob preset here.")
    }

    // MARK: Keys

    @ViewBuilder private func keyCap(_ i: Int) -> some View {
        let key = i < profile.keys.count ? profile.keys[i] : Key()
        KeyCap(index: i, key: key, metrics: metrics, override: overrides[i],
               selected: editor.slot == .key(i),
               pressed: input.pressedKeys.contains(i),
               hasIssue: issueSlots.contains(.key(i)),
               dropTarget: dropKey == i,
               flash: flash.slots.contains(.key(i)))
            .onTapGesture { editor.slot = .key(i) }
            .draggable(EditorModel.slotPayload(i)) {
                KeyCap(index: i, key: key, metrics: PadMetrics(unit: 72)).opacity(0.85)
            }
            .dropDestination(for: String.self) { items, _ in
                editor.drop(items, on: .key(i), uid: uid)
            } isTargeted: { on in
                if on { dropKey = i } else if dropKey == i { dropKey = nil }
            }
            .contextMenu { keyMenu(i, key) }
            .help(keyHelp(i, key))
    }

    @ViewBuilder private func keyMenu(_ i: Int, _ key: Key) -> some View {
        Button("Copy") { editor.copy(key) }
        Button("Paste") { editor.paste(into: i, uid: uid) }
        Button("Clear") { editor.setKey(uid, i, Key(), "Clear Key") }
        Menu("Duplicate to") {
            ForEach(0..<6, id: \.self) { j in
                if j != i {
                    let other = j < profile.keys.count ? profile.keys[j] : Key()
                    Button("B\(j + 1)" + (other.label.isEmpty ? "" : "  (\(other.label))")) {
                        editor.setKey(uid, j, key, "Duplicate Key")
                        editor.flash.pulse(.key(j))
                    }
                }
            }
        }
        Divider()
        Button("Test") { editor.test(.key(i), in: profile) }
    }

    private func keyHelp(_ i: Int, _ key: Key) -> String {
        var s = "B\(i + 1): " + actionSummary(key.tap)
        if let h = key.hold { s += "\nHold + turn: \(h.name)" }
        if key.confirm { s += "\nTap twice to confirm" }
        if let d = key.double { s += "\nDouble-click: " + actionSummary(d) }
        return s + "\nDrag onto another key to swap. Right-click for more."
    }
}
