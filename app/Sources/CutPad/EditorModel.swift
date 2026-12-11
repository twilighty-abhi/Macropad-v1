// Per-window editor state: what is selected, and every edit to the profiles as an undoable
// step (registered on the window's UndoManager, so ⌘Z / ⇧⌘Z work everywhere in the window).
import AppKit
import SwiftUI

enum SidebarItem: Hashable {
    case device
    /// A settings page (General, Meetings, Pad, Screen, Device).
    case settings(SettingsPage)
    case profile(UUID)
}

@MainActor
final class EditorModel: ObservableObject {
    @Published var sidebar: SidebarItem?
    /// nil = the profile itself (name, apps, colour, on-enter).
    @Published var slot: Slot? = .key(0)
    @Published var showNewProfile = false
    /// Pre-chosen app for the new-profile sheet ("" = any app); set to skip to "Start from".
    var newProfileApp: String?
    @Published var alert: String?

    weak var store: ProfileStore?
    weak var undo: UndoManager?
    /// Transient key/knob flashes for the mockup (separate object: only the pad observes it).
    let flash = PadFlash()

    private var coalesceKey: String?
    private var coalesceTime = Date.distantPast
    static let coalesceWindow: TimeInterval = 1.2

    /// The open editor window's model (there is at most one editor window).
    static weak var current: EditorModel?

    func attach(store: ProfileStore, undo: UndoManager?) {
        Self.current = self
        self.store = store
        if let undo { self.undo = undo }
    }

    private var undoManager: UndoManager? { undo ?? NSApp.keyWindow?.undoManager }

    var selectedUID: UUID? { if case .profile(let u) = sidebar { return u }; return nil }
    var selectedProfile: Profile? { selectedUID.flatMap { u in store?.doc.profiles.first { $0.uid == u } } }

    // MARK: Undoable edits

    /// Edits one profile. `coalesce` merges a burst of edits with the same key (typing) into
    /// one undo step.
    func edit(_ uid: UUID, _ name: String, coalesce: String? = nil, _ change: (inout Profile) -> Void) {
        guard let store, let i = store.index(of: uid) else { return }
        let before = store.doc.profiles[i]
        var after = before
        change(&after)
        guard after != before else { return }
        store.doc.profiles[i] = after
        let key = coalesce.map { "\(uid)|\($0)" }
        let now = Date()
        if let key, key == coalesceKey, now.timeIntervalSince(coalesceTime) < Self.coalesceWindow {
            coalesceTime = now
            return
        }
        coalesceKey = key
        coalesceTime = now
        registerProfileUndo(uid, restore: before, name)
    }

    private func registerProfileUndo(_ uid: UUID, restore p: Profile, _ name: String) {
        guard let um = undoManager else { return }
        um.registerUndo(withTarget: self) { me in
            guard let store = me.store, let i = store.index(of: uid) else { return }
            let current = store.doc.profiles[i]
            store.doc.profiles[i] = p
            me.coalesceKey = nil
            me.registerProfileUndo(uid, restore: current, name)
            if me.selectedUID != uid { me.sidebar = .profile(uid) }
        }
        um.setActionName(name)
    }

    /// Structural edits (add, delete, reorder, import, rename): snapshots the whole document.
    func editDoc(_ name: String, _ change: (ProfileStore) -> Void) {
        guard let store else { return }
        let before = store.doc
        change(store)
        guard store.doc != before else { return }
        coalesceKey = nil
        registerDocUndo(restore: before, name)
    }

    private func registerDocUndo(restore d: ProfilesDoc, _ name: String) {
        guard let um = undoManager else { return }
        um.registerUndo(withTarget: self) { me in
            guard let store = me.store else { return }
            let current = store.doc
            store.doc = d
            me.coalesceKey = nil
            me.registerDocUndo(restore: current, name)
            me.fixSelection()
        }
        um.setActionName(name)
    }

    /// Keeps the sidebar selection pointing at an existing profile.
    func fixSelection() {
        guard let store else { return }
        if case .profile(let u) = sidebar, store.index(of: u) == nil {
            sidebar = store.doc.profiles.first.map { .profile($0.uid) } ?? .device
        }
    }

    // MARK: Slots

    func setKey(_ uid: UUID, _ i: Int, _ key: Key, _ name: String = "Change Key") {
        edit(uid, name) { p in
            while p.keys.count < 6 { p.keys.append(Key()) }
            p.keys[i] = key
        }
    }

    func setKnob(_ uid: UUID, _ knob: Knob, _ name: String = "Change Knob") {
        edit(uid, name) { $0.knob = knob }
    }

    func swapKeys(_ uid: UUID, _ a: Int, _ b: Int) {
        guard a != b else { return }
        edit(uid, "Swap Keys") { p in
            while p.keys.count < 6 { p.keys.append(Key()) }
            p.keys.swapAt(a, b)
        }
        if slot == .key(a) { slot = .key(b) } else if slot == .key(b) { slot = .key(a) }
    }

    // MARK: Drag & drop

    static let slotPrefix = "cutpad-slot:"
    static func slotPayload(_ i: Int) -> String { slotPrefix + String(i) }
    static func slotIndex(_ s: String) -> Int? {
        s.hasPrefix(slotPrefix) ? Int(s.dropFirst(slotPrefix.count)).flatMap { (0..<6).contains($0) ? $0 : nil } : nil
    }

    /// True if one of the payloads can land on `slot`.
    static func accepts(_ items: [String], on slot: Slot) -> Bool {
        items.contains { s in
            switch slot {
            case .key: return PresetDrag.keyPresetID(s) != nil || slotIndex(s) != nil
            case .knob: return PresetDrag.knobPresetID(s) != nil
            }
        }
    }

    @discardableResult
    func drop(_ items: [String], on target: Slot, uid: UUID) -> Bool {
        let cat = PresetCatalog.shared
        for s in items {
            switch target {
            case .key(let i):
                if let id = PresetDrag.keyPresetID(s), let p = cat.keyPreset(id: id) {
                    setKey(uid, i, p.key)
                    slot = target
                    flash.pulse(target)
                    return true
                }
                if let from = Self.slotIndex(s) {
                    guard from != i else { return false }
                    swapKeys(uid, from, i)
                    flash.pulse(target)
                    return true
                }
            case .knob:
                if let id = PresetDrag.knobPresetID(s), let p = cat.knobPreset(id: id) {
                    setKnob(uid, p.knob)
                    slot = .knob
                    flash.pulse(.knob)
                    return true
                }
            }
        }
        return false
    }

    /// Applies a library preset to the selected slot (double-click / Return in the library).
    func apply(keyPreset p: KeyPreset) {
        guard let uid = selectedUID else { return }
        let i: Int
        if case .key(let k) = slot { i = k } else { i = 0; slot = .key(0) }
        setKey(uid, i, p.key)
        flash.pulse(.key(i))
    }

    func apply(knobPreset p: KnobPreset) {
        guard let uid = selectedUID else { return }
        setKnob(uid, p.knob)
        slot = .knob
        flash.pulse(.knob)
    }

    /// Fills the selected profile's keys and knob from a template (keeps name, apps, colour).
    func apply(template t: ProfileTemplate) {
        guard let uid = selectedUID else { return }
        edit(uid, "Apply Template") { p in
            p.knob = t.knob
            p.keys = Array((t.keys + Array(repeating: Key(), count: 6)).prefix(6))
        }
        for i in 0..<6 { flash.pulse(.key(i)) }
    }

    // MARK: Clipboard (own pasteboard types, so keys paste across profiles)

    static let keyType = NSPasteboard.PasteboardType("app.cutpad.key")
    static let knobType = NSPasteboard.PasteboardType("app.cutpad.knob")

    func copy(_ key: Key) {
        guard let d = try? JSONEncoder().encode(key) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(d, forType: Self.keyType)
    }

    func copy(_ knob: Knob) {
        guard let d = try? JSONEncoder().encode(knob) else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setData(d, forType: Self.knobType)
    }

    var pasteboardKey: Key? {
        NSPasteboard.general.data(forType: Self.keyType).flatMap { try? JSONDecoder().decode(Key.self, from: $0) }
    }
    var pasteboardKnob: Knob? {
        NSPasteboard.general.data(forType: Self.knobType).flatMap { try? JSONDecoder().decode(Knob.self, from: $0) }
    }

    func paste(into i: Int, uid: UUID) {
        guard let k = pasteboardKey else { NSSound.beep(); return }
        setKey(uid, i, k, "Paste Key")
        flash.pulse(.key(i))
    }

    func pasteKnob(uid: UUID) {
        guard let k = pasteboardKnob else { NSSound.beep(); return }
        setKnob(uid, k, "Paste Knob")
        flash.pulse(.knob)
    }

    /// "Test": shows the key firing on the mockup (nothing is sent to the Mac or the pad).
    func test(_ s: Slot, in p: Profile) {
        switch s {
        case .key(let i) where i < p.keys.count:
            let k = p.keys[i]
            flash.pulse(s, toast: k.toast.isEmpty ? k.label : k.toast)
        default:
            flash.pulse(s, toast: p.knob.label)
        }
    }
}

/// Short-lived visual feedback on the pad mockup.
@MainActor
final class PadFlash: ObservableObject {
    @Published private(set) var slots: Set<Slot> = []
    @Published private(set) var toast: String?
    @Published private(set) var led = false
    private var toastWork: DispatchWorkItem?

    func pulse(_ s: Slot, toast t: String? = nil) {
        slots.insert(s)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in self?.slots.remove(s) }
        guard let t, !t.isEmpty else { return }
        toast = String(t.prefix(Limits.toast))
        led = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.led = false }
        toastWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.toast = nil }
        toastWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: w)
    }
}

/// OLED label for an action, keeping the user's own label (spec: ≤6 / ≤10 chars).
enum AutoLabel {
    /// Applies a new action to a key, updating label/toast when they are empty or were the
    /// previous automatic suggestion.
    static func setTap(_ new: Action, on k: inout Key) {
        let oldLabel = LabelSuggest.label(for: k.tap)
        let oldToast = LabelSuggest.toast(for: k.tap)
        k.tap = new
        let l = LabelSuggest.label(for: new)
        if !l.isEmpty, k.label.isEmpty || k.label == oldLabel || isPlaceholder(k.label) { k.label = l }
        let t = LabelSuggest.toast(for: new)
        if !t.isEmpty, k.toast.isEmpty || k.toast == oldToast { k.toast = t }
    }

    /// "KEY 1"…"KEY 6": the labels of a blank profile.
    static func isPlaceholder(_ s: String) -> Bool {
        s.count == 5 && s.hasPrefix("KEY ") && ("1"..."6").contains(String(s.last!))
    }
}
