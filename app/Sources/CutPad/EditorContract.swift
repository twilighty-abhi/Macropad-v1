// SHARED CONTRACT for the "easy configuration" work (coordinator-owned; agents: use, don't edit).
// - KeyPreset / KnobPreset / ProfileTemplate: ready-made things the user applies in one click
//   or by drag-and-drop. Content comes from PresetLibrary.build() (PresetLibrary.swift).
// - PresetDrag: the drag payload format between the library panel and the pad mockup.
// - EditorNav: lets any view (menu bar, onboarding) ask the editor window to show a profile/slot.
import AppKit
import Foundation

struct KeyPreset: Identifiable, Hashable {
    let id: String            // stable: "media.playpause", "app:com.apple.Music", "url:…"
    let category: String      // one of PresetCategory.all
    let title: String         // human: "Play / Pause"
    let symbol: String        // SF Symbol name
    let key: Key              // ready to drop: label ≤6, toast ≤10, tap, hold, confirm, bind
    var subtitle: String = "" // e.g. "⌘⇧4" or "Opens Music"
    var keywords: [String] = []
}

struct KnobPreset: Identifiable, Hashable {
    let id: String            // "knob.volume"
    let title: String         // "Volume"
    let symbol: String
    let knob: Knob
    var subtitle: String = ""
}

struct ProfileTemplate: Identifiable, Hashable {
    let id: String            // "template.generic-app"
    let title: String
    let symbol: String
    let summary: String
    let knob: Knob
    let keys: [Key]           // exactly 6
}

enum PresetCategory {
    static let all = ["Media", "System", "Screenshots", "Apps", "Web", "Editing", "Meetings",
                      "Video", "Photo", "Code & AI", "Text & Macros", "Pad"]
}

enum PresetDrag {
    /// Drag payload is a plain String: "cutpad-preset:<KeyPreset.id>" (use .draggable(String)
    /// / .dropDestination(for: String.self)). Knob presets use "cutpad-knob:<id>".
    static let keyPrefix = "cutpad-preset:"
    static let knobPrefix = "cutpad-knob:"
    static func payload(_ p: KeyPreset) -> String { keyPrefix + p.id }
    static func payload(_ p: KnobPreset) -> String { knobPrefix + p.id }
    static func keyPresetID(_ s: String) -> String? { s.hasPrefix(keyPrefix) ? String(s.dropFirst(keyPrefix.count)) : nil }
    static func knobPresetID(_ s: String) -> String? { s.hasPrefix(knobPrefix) ? String(s.dropFirst(knobPrefix.count)) : nil }
}

@MainActor
final class PresetCatalog: ObservableObject {
    static let shared = PresetCatalog()
    @Published private(set) var keyPresets: [KeyPreset] = []
    @Published private(set) var knobPresets: [KnobPreset] = []
    @Published private(set) var templates: [ProfileTemplate] = []

    private init() { reload() }

    /// Rebuilds from PresetLibrary (cheap; call when the library panel appears).
    func reload() {
        let lib = PresetLibrary.build()
        keyPresets = lib.keys; knobPresets = lib.knobs; templates = lib.templates
    }
    func keyPreset(id: String) -> KeyPreset? {
        keyPresets.first { $0.id == id } ?? PresetLibrary.dynamicKeyPreset(id: id)
    }
    func knobPreset(id: String) -> KnobPreset? { knobPresets.first { $0.id == id } }
    func template(id: String) -> ProfileTemplate? { templates.first { $0.id == id } }
    /// Case-insensitive match on title, subtitle, category, keywords.
    func search(_ q: String) -> [KeyPreset] {
        let t = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return keyPresets }
        return keyPresets.filter { p in
            ([p.title, p.subtitle, p.category] + p.keywords).contains { $0.lowercased().contains(t) }
        }
    }
}

/// Ask the editor window to select a profile (by Profile.id string) and optionally a slot.
/// MainWindow observes `request`, applies it, then sets it back to nil.
@MainActor
final class EditorNav: ObservableObject {
    static let shared = EditorNav()
    struct Request: Equatable {
        var profileID: String
        var slot: Slot?
        /// Open this settings page instead of a profile.
        var settings: SettingsPage?
    }
    @Published var request: Request?
    private init() {}
}
