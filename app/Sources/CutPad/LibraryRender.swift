// Dev aid for the self-test (CUTPAD_RENDER_DIR): renders the action library and the action
// editor to PNGs through an offscreen window, so AppKit-backed controls (text fields,
// pickers, scroll views) draw too, unlike ImageRenderer.
import AppKit
import SwiftUI

@MainActor
enum LibraryRender {
    static func render(to dir: URL, store: ProfileStore) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        LibraryApps.scanNow()
        PresetCatalog.shared.reload()
        let noop = LibraryApplyAction(key: { _ in }, knob: { _ in }, template: { _ in }, target: "Key B2")

        snap(LibraryRenderHost(tab: .keys, query: "").environment(\.libraryApply, noop), store, CGSize(width: 290, height: 760),
             dir.appendingPathComponent("library-keys.png"))
        snap(LibraryRenderHost(tab: .keys, query: "zoom").environment(\.libraryApply, noop), store, CGSize(width: 290, height: 560),
             dir.appendingPathComponent("library-search.png"))
        snap(LibraryRenderHost(tab: .keys, query: "qqqxyz"), store, CGSize(width: 290, height: 360),
             dir.appendingPathComponent("library-miss.png"))
        snap(LibraryRenderHost(tab: .knob, query: "").environment(\.libraryApply, noop), store, CGSize(width: 290, height: 640),
             dir.appendingPathComponent("library-knob.png"))
        snap(LibraryRenderHost(tab: .profiles, query: "").environment(\.libraryApply, noop), store, CGSize(width: 290, height: 760),
             dir.appendingPathComponent("library-templates.png"))

        let samples: [(String, Action)] = [
            ("keys", .keys(["CMD", "SHIFT", "FOUR"])),
            ("app", .host("open_app", arg: "com.apple.Safari")),
            ("url", .host("open_url", arg: "https://claude.ai/new")),
            ("shortcut", .host("shortcut", arg: "Toggle Do Not Disturb")),
            ("meeting", .host("mic_toggle", arg: nil)),
            ("multi", .multi([.text("continue"), .keys(["ENTER"])], delayMs: 40)),
        ]
        for (name, a) in samples {
            snap(EditorRenderHost(action: a), store, CGSize(width: 460, height: name == "multi" ? 520 : 300),
                 dir.appendingPathComponent("editor-\(name).png"))
        }
        print("        rendered library/editor to \(dir.path)")
    }

    private static func snap<V: View>(_ v: V, _ store: ProfileStore, _ size: CGSize, _ url: URL) {
        let hv = NSHostingView(rootView: v.environmentObject(store).frame(width: size.width, height: size.height))
        hv.frame = NSRect(origin: .zero, size: size)
        let w = NSWindow(contentRect: hv.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.contentView = hv
        w.orderBack(nil)
        for _ in 0..<6 { hv.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.08)) }
        if let rep = hv.bitmapImageRepForCachingDisplay(in: hv.bounds) {
            hv.cacheDisplay(in: hv.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: url)
        }
        w.orderOut(nil)
    }
}

private struct LibraryRenderHost: View {
    let tab: ActionLibraryView.LibraryTab
    let query: String
    var body: some View { ActionLibraryView(initialTab: tab, initialQuery: query) }
}

private struct EditorRenderHost: View {
    @State var action: Action
    var body: some View {
        Form { Section("Tap") { ActionEditor(action: $action, title: "Action") } }
            .formStyle(.grouped)
    }
}
