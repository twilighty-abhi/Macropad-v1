// How the editor window lets the action library apply presets (double-click or "+").
//
//   ActionLibraryView()
//       .environment(\.libraryApply, LibraryApplyAction(
//           key: { preset in /* put preset.key into the selected key slot */ },
//           knob: { preset in /* put preset.knob into the profile's knob */ },
//           template: { t in /* optional: fill the profile from t.keys + t.knob */ },
//           target: "Key B3"))           // optional: what "+" will change, shown in the footer
//
// A nil closure hides/disables the matching "+" buttons (e.g. pass key: nil when the knob is
// selected). Drag and drop needs none of this: rows carry PresetDrag payloads.
import SwiftUI

struct LibraryApplyAction {
    var key: ((KeyPreset) -> Void)? = nil
    var knob: ((KnobPreset) -> Void)? = nil
    var template: ((ProfileTemplate) -> Void)? = nil
    /// Human name of what "+" will change ("Key B3", "Knob"); nil = say nothing.
    var target: String? = nil
}

private struct LibraryApplyKey: EnvironmentKey {
    static let defaultValue = LibraryApplyAction()
}

extension EnvironmentValues {
    var libraryApply: LibraryApplyAction {
        get { self[LibraryApplyKey.self] }
        set { self[LibraryApplyKey.self] = newValue }
    }
}

extension View {
    /// Shorthand for `.environment(\.libraryApply, …)`.
    func libraryApply(key: ((KeyPreset) -> Void)? = nil, knob: ((KnobPreset) -> Void)? = nil,
                      template: ((ProfileTemplate) -> Void)? = nil, target: String? = nil) -> some View {
        environment(\.libraryApply, LibraryApplyAction(key: key, knob: knob, template: template, target: target))
    }
}

/// The profiles the library offers "Go to <profile>" presets for, and profile-name lookup
/// for LabelSuggest. ActionLibraryView keeps it in sync with the ProfileStore.
enum LibraryProfiles {
    private static let lock = NSLock()
    private static var _list: [(id: String, name: String)] = []

    static var list: [(id: String, name: String)] { lock.lock(); defer { lock.unlock() }; return _list }

    /// Returns true when the list changed.
    @discardableResult
    static func update(_ profiles: [Profile]) -> Bool {
        let new = profiles.map { (id: $0.id, name: $0.name) }
        lock.lock(); defer { lock.unlock() }
        if new.map(\.id) == _list.map(\.id) && new.map(\.name) == _list.map(\.name) { return false }
        _list = new
        return true
    }

    static func name(for id: String) -> String? { list.first { $0.id == id }?.name }
}
