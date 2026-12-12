// Import / export of profiles as .cutpad files: a pretty-printed ProfilesDoc JSON that holds
// just the chosen profiles (plus the settings of the Mac it came from, which import ignores).
// Contract used by the editor agent:
//   store.exportData(profileUIDs:) -> Data      (a .cutpad file: a ProfilesDoc JSON with just those profiles)
//   store.importData(_:) throws -> [UUID]        (adds profiles, renaming clashing ids; returns new uids)
import AppKit
import Foundation
import UniformTypeIdentifiers

enum ProfileTransferError: LocalizedError, Equatable {
    case notProfiles(String)
    case empty
    case invalid([String])

    var errorDescription: String? {
        switch self {
        case .notProfiles(let why): return "This isn't a CutPad profiles file (\(why))."
        case .empty: return "The file has no profiles in it."
        case .invalid(let m):
            return "The profiles in this file have problems: " + m.prefix(3).joined(separator: "; ")
                + (m.count > 3 ? " (and \(m.count - 3) more)" : "")
        }
    }
}

extension ProfileStore {
    static let transferExtension = "cutpad"
    static var transferType: UTType { UTType(filenameExtension: transferExtension) ?? .json }

    /// A .cutpad file holding the given profiles (in sidebar order), pretty-printed.
    func exportData(profileUIDs: [UUID]) -> Data {
        let want = Set(profileUIDs)
        let d = ProfilesDoc(version: doc.version, settings: doc.settings,
                            profiles: doc.profiles.filter { want.contains($0.uid) })
        return (try? ProfileCoding.pretty(d)) ?? Data()
    }

    /// Adds the profiles of a .cutpad (or profiles.json) file after the existing ones.
    /// Clashing ids become `id-2`, `id-3`…; clashing names get a number too ("EDIT 2").
    /// Profile-switch actions between the imported profiles follow their renamed ids.
    /// Throws if the data isn't a profiles file or the imported profiles don't validate.
    /// Returns the new profiles' uids, in file order.
    @discardableResult
    func importData(_ data: Data) throws -> [UUID] {
        let incoming: ProfilesDoc
        do { incoming = try ProfileCoding.decode(data) } catch {
            throw ProfileTransferError.notProfiles(Self.shortDecodeError(error))
        }
        guard !incoming.profiles.isEmpty else { throw ProfileTransferError.empty }

        var d = doc
        var ids = Set(d.profiles.map(\.id))
        var names = Set(d.profiles.map { $0.name.uppercased() })
        var idMap: [String: String] = [:]
        var added: [Profile] = []
        for var p in incoming.profiles {
            p.uid = UUID()
            let newId = Self.uniqueId(base: p.id, taken: ids)
            if idMap[p.id] == nil { idMap[p.id] = newId }
            p.id = newId
            ids.insert(newId)
            p.name = Self.uniqueName(p.name.isEmpty ? "IMPORT" : p.name, taken: names)
            names.insert(p.name.uppercased())
            added.append(p)
        }
        // Rewrite switches between imported profiles to their new ids.
        added = added.map { Self.rewriteProfileRefs($0, idMap) }

        d.profiles.append(contentsOf: added)
        let newUIDs = Set(added.map(\.uid))
        // A switch to a profile this Mac doesn't have is left for the user to fix in the editor
        // (it shows as a problem); anything else broken rejects the file.
        let problems = Validator.validate(d)
            .filter { $0.severity == .error && $0.profileUID.map(newUIDs.contains) == true }
            .map(\.message)
            .filter { !$0.contains("switches to unknown profile") }
        guard problems.isEmpty else { throw ProfileTransferError.invalid(problems) }
        doc = d
        return added.map(\.uid)
    }

    // MARK: Helpers (static so they're testable)

    /// "resolve-edit" → "resolve-edit-2" if taken. Result is a valid id (a–z, 0–9, -, ≤24).
    static func uniqueId(base: String, taken: Set<String>) -> String {
        var b = String(base.lowercased().map { ($0.isASCII && ($0.isLetter || $0.isNumber)) ? $0 : "-" })
        while b.contains("--") { b = b.replacingOccurrences(of: "--", with: "-") }
        b = b.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if b.isEmpty { b = "profile" }
        b = String(b.prefix(Limits.profileId))
        if !taken.contains(b) { return b }
        var n = 2
        while true {
            let suffix = "-\(n)"
            let c = String(b.prefix(Limits.profileId - suffix.count)) + suffix
            if !taken.contains(c) { return c }
            n += 1
        }
    }

    /// "EDIT" → "EDIT 2" if taken (case-insensitive), kept within the 10-char name limit.
    static func uniqueName(_ base: String, taken: Set<String>) -> String {
        let b = String(base.prefix(Limits.profileName))
        if !taken.contains(b.uppercased()) { return b }
        var n = 2
        while true {
            let suffix = " \(n)"
            let c = String(b.prefix(Limits.profileName - suffix.count)).trimmingCharacters(in: .whitespaces) + suffix
            if !taken.contains(c.uppercased()) { return c }
            n += 1
        }
    }

    static func rewriteProfileRefs(_ p: Profile, _ map: [String: String]) -> Profile {
        func fix(_ a: Action) -> Action {
            switch a {
            case .profile(let to): return .profile(map[to] ?? to)
            case .multi(let s, let delay): return .multi(s.map(fix), delayMs: delay)
            default: return a
            }
        }
        var p = p
        p.onEnter = p.onEnter.map(fix)
        p.knob.press = fix(p.knob.press)
        p.knob.doublePress = p.knob.doublePress.map(fix)
        p.knob.turn.left = fix(p.knob.turn.left)
        p.knob.turn.right = fix(p.knob.turn.right)
        p.knob.turn.fastLeft = p.knob.turn.fastLeft.map(fix)
        p.knob.turn.fastRight = p.knob.turn.fastRight.map(fix)
        for k in p.keys.indices {
            p.keys[k].tap = fix(p.keys[k].tap)
            p.keys[k].double = p.keys[k].double.map(fix)
            if var h = p.keys[k].hold { h.left = fix(h.left); h.right = fix(h.right); p.keys[k].hold = h }
        }
        return p
    }

    private static func shortDecodeError(_ e: Error) -> String {
        switch e as? DecodingError {
        case .dataCorrupted?: return "not valid JSON"
        case .keyNotFound(let k, _)?: return "missing “\(k.stringValue)”"
        case .typeMismatch(_, let c)?, .valueNotFound(_, let c)?:
            return "unexpected value at \(c.codingPath.map(\.stringValue).joined(separator: "."))"
        default: return e.localizedDescription
        }
    }
}

// MARK: - Panels (menu bar, Settings › Device, editor)

@MainActor
enum ProfileTransferUI {
    /// Save panel for the given profiles. Returns true if a file was written.
    @discardableResult
    static func export(_ uids: [UUID], from store: ProfileStore) -> Bool {
        let chosen = store.doc.profiles.filter { uids.contains($0.uid) }
        guard !chosen.isEmpty else { return false }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [ProfileStore.transferType]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        let base = chosen.count == 1 ? chosen[0].name.capitalized : "CutPad Profiles"
        panel.nameFieldStringValue = "\(base).\(ProfileStore.transferExtension)"
        panel.message = chosen.count == 1 ? "Export the \(chosen[0].name) profile"
            : "Export \(chosen.count) profiles"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        do {
            try store.exportData(profileUIDs: chosen.map(\.uid)).write(to: url, options: .atomic)
            return true
        } catch {
            alert("Couldn't export", error.localizedDescription)
            return false
        }
    }

    static func exportAll(from store: ProfileStore) {
        export(store.doc.profiles.map(\.uid), from: store)
    }

    /// Actions in a profiles file that run code or launch something on this Mac: shell and
    /// AppleScript commands, and URLs that aren't plain web links. A shared file can hide
    /// `curl … | sh` behind a harmless label, so imports list these and ask first.
    static func riskyActions(in data: Data) -> [String] {
        guard let d = try? ProfileCoding.decode(data) else { return [] }
        var out: [String] = []
        func scan(_ a: Action?, _ whereText: String) {
            switch a {
            case .host(let h, let arg)?:
                let v = (arg ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if h == "shell" || h == "applescript" {
                    out.append("\(whereText): \(h == "shell" ? "shell" : "AppleScript") “\(v.prefix(200))”")
                } else if h == "open_url", let scheme = URL(string: v)?.scheme?.lowercased(),
                          !["http", "https", "mailto"].contains(scheme) {
                    out.append("\(whereText): opens “\(v.prefix(200))”")
                }
            case .multi(let steps, _)?: steps.forEach { scan($0, whereText) }
            default: break
            }
        }
        for p in d.profiles {
            scan(p.onEnter, "\(p.name) on enter")
            for (n, a) in [("knob left", p.knob.turn.left), ("knob right", p.knob.turn.right), ("knob press", p.knob.press)] { scan(a, "\(p.name) \(n)") }
            scan(p.knob.turn.fastLeft, "\(p.name) knob fast left"); scan(p.knob.turn.fastRight, "\(p.name) knob fast right")
            scan(p.knob.doublePress, "\(p.name) knob double-press")
            for (i, k) in p.keys.enumerated() {
                let n = "\(p.name) B\(i + 1)" + (k.label.isEmpty ? "" : " (\(k.label))")
                scan(k.tap, n); scan(k.double, n + " double"); scan(k.hold?.left, n + " hold"); scan(k.hold?.right, n + " hold")
            }
        }
        return out
    }

    /// Asks before importing a file whose actions run commands. True = go ahead.
    @MainActor
    static func confirmRiskyImport(_ data: Data, fileName: String) -> Bool {
        let risky = riskyActions(in: data)
        guard !risky.isEmpty else { return true }
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "“\(fileName)” has actions that run commands on this Mac"
        a.informativeText = "Only import it if you trust where it came from. These run when you press the key:\n\n"
            + risky.prefix(12).joined(separator: "\n")
            + (risky.count > 12 ? "\n…and \(risky.count - 12) more" : "")
        a.addButton(withTitle: "Cancel")
        a.addButton(withTitle: "Import Anyway")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertSecondButtonReturn
    }

    /// Open panel; imports every chosen file. Returns the new profiles' uids.
    @discardableResult
    static func importFiles(into store: ProfileStore) -> [UUID] {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [ProfileStore.transferType, .json]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Choose .cutpad files to add their profiles"
        panel.prompt = "Import"
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK else { return [] }
        var all: [UUID] = []
        var failed: [String] = []
        for url in panel.urls {
            do {
                let data = try Data(contentsOf: url)
                guard confirmRiskyImport(data, fileName: url.lastPathComponent) else { continue }
                all += try store.importData(data)
            } catch {
                failed.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if !failed.isEmpty { alert("Some files couldn't be imported", failed.joined(separator: "\n")) }
        return all
    }

    /// Import, then show the first new profile in the editor.
    static func importAndShow(_ model: AppModel) {
        let uids = importFiles(into: model.store)
        guard let first = uids.first, let p = model.store.doc.profiles.first(where: { $0.uid == first }) else { return }
        EditorNav.shared.request = .init(profileID: p.id, slot: nil)
        WindowTracker.shared.showMainWindow(model)
    }

    private static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.runModal()
    }
}
