// Entry point. `CutPad --selftest` runs the headless tests (see SelfTest.swift);
// otherwise the menu-bar app starts.
import AppKit
import CutPadSystem
import SwiftUI

@main
enum Entry {
    static func main() {
        // `CutPad --profiles-hash <file>`: content hash used for "older app default" detection.
        if let i = CommandLine.arguments.firstIndex(of: "--profiles-hash"), i + 1 < CommandLine.arguments.count {
            let doc = (try? Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[i + 1]))).flatMap { try? ProfileCoding.decode($0) }
            print(MainActor.assumeIsolated { doc.flatMap { AppModel.hash($0) } } ?? "error")
            exit(doc == nil ? 1 : 0)
        }
        if CommandLine.arguments.contains("--selftest") {
            SelfTest.runAndExit()
        }
        CutPadApp.main()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var model: AppModel!

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Move-to-Applications, first-run login item, `--unregister-login-item` (Install.swift).
        if Install.handleLaunch() { return }
        // Agent app: menu bar only until the main window is opened (LSUIElement in the .app;
        // set explicitly too so `swift run` behaves the same).
        if !WindowTracker.shared.mainWindowVisible {
            NSApp.setActivationPolicy(.accessory)
        }
        AppDelegate.model.start()
        ControlServer.shared.start(model: AppDelegate.model)   // spec §9: agents/CLI
        Onboarding.showIfFirstLaunch(AppDelegate.model)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.model.store.saveNow()
        ControlServer.shared.stop()
    }
}

/// Owns the editor and Settings windows. They are AppKit windows built on demand and torn
/// down when closed, so their SwiftUI view trees (tens of MB) are released instead of being
/// kept by `Window`/`Settings` scenes for the rest of the session. Shows a Dock icon while a
/// CutPad window is open and goes back to an accessory (menu-bar-only) app when none is.
@MainActor
final class WindowTracker: NSObject, NSWindowDelegate {
    static let shared = WindowTracker()
    private var open: Set<String> = []
    private var windows: [String: NSWindow] = [:]
    private var reliefWork: DispatchWorkItem?
    var mainWindowVisible: Bool { !open.isEmpty }

    func showMainWindow(_ model: AppModel) {
        if bringToFront("main") { return }
        let host = NSHostingController(rootView: MainWindow().environmentObjects(model))
        host.sceneBridgingOptions = [.toolbars, .title]
        let w = makeWindow("main", host, size: NSSize(width: 1100, height: 760),
                           style: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView])
        w.title = "CutPad"
        w.toolbarStyle = .unified
        if !w.setFrameUsingName("CutPadMainWindow") { w.center() }
        w.setFrameAutosaveName("CutPadMainWindow")
        present("main", w)
        model.setWindowOpen(true)
    }

    func showSettings(_ model: AppModel) {
        if bringToFront("settings") { return }
        // Same look as a SwiftUI Settings scene: toolbar tabs, window titled after the tab.
        let tabs = SettingsTabs()
        tabs.tabStyle = .toolbar
        func tab<V: View>(_ title: String, _ symbol: String, _ v: V) {
            let c = NSHostingController(rootView: v.frame(width: Self.settingsSize.width, height: Self.settingsSize.height).environmentObjects(model))
            let item = NSTabViewItem(viewController: c)
            item.label = title
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
            tabs.addTabViewItem(item)
        }
        tab("General", "gearshape", GeneralSettings())
        tab("Meetings", "video", MeetingSettings())
        tab("Pad", "dial.medium", PadSettings())
        tab("Device", "cable.connector", DeviceSettings())
        let w = makeWindow("settings", tabs, size: Self.settingsSize,
                           style: [.titled, .closable, .miniaturizable])
        w.toolbarStyle = .preference
        w.title = tabs.tabViewItems.first?.label ?? "Settings"
        if !w.setFrameUsingName("CutPadSettingsWindow") { w.center() }
        w.setFrameAutosaveName("CutPadSettingsWindow")
        present("settings", w)
    }

    static let settingsSize = NSSize(width: 600, height: 520)

    /// Opens Settings on a tab ("General", "Meetings", "Pad", "Device").
    func showSettings(_ model: AppModel, tab: String) {
        showSettings(model)
        guard let tabs = windows["settings"]?.contentViewController as? NSTabViewController,
              let i = tabs.tabViewItems.firstIndex(where: { $0.label == tab }) else { return }
        tabs.selectedTabViewItemIndex = i
    }

    /// The Setup checklist (first launch, menu bar "Setup…").
    func showSetup(_ model: AppModel) {
        if bringToFront("setup") { return }
        let view = OnboardingView(onDone: { [weak self] in self?.windows["setup"]?.close() })
        let host = NSHostingController(rootView: view.environmentObjects(model))
        host.sizingOptions = [.preferredContentSize]
        let w = makeWindow("setup", host, size: NSSize(width: 600, height: 640),
                           style: [.titled, .closable, .miniaturizable])
        w.title = "CutPad Setup"
        w.center()
        present("setup", w)
    }

    private func bringToFront(_ id: String) -> Bool {
        guard let w = windows[id] else { return false }
        NSApp.activate(ignoringOtherApps: true)
        w.makeKeyAndOrderFront(nil)
        return true
    }

    private func makeWindow(_ id: String, _ vc: NSViewController, size: NSSize, style: NSWindow.StyleMask) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: style, backing: .buffered, defer: true)
        w.contentViewController = vc
        w.isReleasedWhenClosed = false
        w.identifier = NSUserInterfaceItemIdentifier(id)
        w.delegate = self
        w.setContentSize(size)
        return w
    }

    private func present(_ id: String, _ w: NSWindow) {
        reliefWork?.cancel(); reliefWork = nil
        windows[id] = w
        opened(id)
        w.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        guard let w = notification.object as? NSWindow, let id = w.identifier?.rawValue, windows[id] === w else { return }
        windows[id] = nil
        w.delegate = nil
        // Drop the content after AppKit is done closing, releasing the SwiftUI view tree.
        DispatchQueue.main.async { w.contentViewController = nil }
        if id == "main" {
            AppInfo.clearCache()
            AppDelegate.model?.setWindowOpen(false)
        }
        closed(id)
        if windows.isEmpty {
            // Hand the freed heap pages back to the OS once the teardown is done.
            let r = DispatchWorkItem { malloc_zone_pressure_relief(nil, 0) }
            reliefWork = r
            DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: r)
        }
    }

    func opened(_ id: String) {
        if ProcessInfo.processInfo.environment["CUTPAD_DEBUG"] != nil { FileHandle.standardError.write("window opened: \(id)\n".data(using: .utf8)!) }
        open.insert(id)
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    func closed(_ id: String) {
        open.remove(id)
        if open.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                if self.open.isEmpty { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
}

/// Settings tabs; the window is titled after the selected tab, like a SwiftUI Settings scene.
final class SettingsTabs: NSTabViewController {
    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        if let l = item?.label { view.window?.title = l }
    }
}

struct CutPadApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    /// Not observed here: the App body must not be re-evaluated on model changes.
    private let model: AppModel

    init() {
        let m = AppModel()
        AppDelegate.model = m
        model = m
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContent()
                .environmentObjects(model)
        } label: {
            MenuBarLabel(badge: model.link.badge)
        }
        .menuBarExtraStyle(.menu)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandGroup(after: .newItem) {
                Button("Import Profiles…") { ProfileTransferUI.importAndShow(model) }
                    .keyboardShortcut("i", modifiers: [.command, .shift])
                Button("Export All Profiles…") { ProfileTransferUI.exportAll(from: model.store) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { WindowTracker.shared.showSettings(model) }
                    .keyboardShortcut(",")
            }
        }
    }
}

extension View {
    func environmentObjects(_ m: AppModel) -> some View {
        self.environmentObject(m)
            .environmentObject(m.store)
            .environmentObject(m.link)
            .environmentObject(m.meeting)
            .environmentObject(m.bridge)
            .environmentObject(m.output)
            .environmentObject(m.sync)
    }
}
