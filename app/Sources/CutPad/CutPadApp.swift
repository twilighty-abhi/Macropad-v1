// Entry point. `CutPad --selftest` runs the headless tests (see SelfTest.swift);
// otherwise the menu-bar app starts.
import AppKit
import CutPadSystem
import os
import SwiftUI

/// App lifecycle events in the unified log, so an unexpected exit can be explained later:
/// `log show --predicate 'subsystem == "com.cutpad.app"' --last 1d`
let lifecycleLog = Logger(subsystem: "com.cutpad.app", category: "lifecycle")

@main
enum Entry {
    static func main() {
        // A write to a pipe or socket whose reader has gone (a finished osascript, a closed
        // CLI client) must fail with EPIPE, not kill the whole app with SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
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
    /// Set by the menu bar's "Quit CutPad", the one place a quit is always meant.
    static var quitRequested = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Move-to-Applications, first-run login item, `--unregister-login-item` (Install.swift).
        if Install.handleLaunch() { return }
        // CutPad has no window most of the time, which makes it look idle to macOS. It drives
        // the pad all day, so it must never be quit silently by automatic or sudden termination.
        ProcessInfo.processInfo.disableAutomaticTermination("CutPad drives the macropad")
        ProcessInfo.processInfo.disableSuddenTermination()
        lifecycleLog.notice("launched \(Bundle.main.bundleURL.path, privacy: .public) pid \(getpid())")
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

    /// ⌘Q pressed while CutPad is the active app but shows no window (just after its window
    /// closed, before focus moved on) was meant for some other app: don't quit the menu bar
    /// app for it. Quit from the menu bar item, a Quit Apple event (logout, restart, the
    /// installer) or ⌘Q with a CutPad window open still quits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let event = NSAppleEventManager.shared().currentAppleEvent
        let isQuitEvent = event?.eventClass == kCoreEventClass && event?.eventID == kAEQuitApplication
        if AppDelegate.quitRequested || isQuitEvent || WindowTracker.shared.mainWindowVisible {
            lifecycleLog.notice("quitting (\(AppDelegate.quitRequested ? "menu" : isQuitEvent ? "quit event" : "window open", privacy: .public))")
            return .terminateNow
        }
        lifecycleLog.notice("ignored a quit with no CutPad window open")
        return .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        AppDelegate.model.store.saveNow()
        ControlServer.shared.stop()
    }
}

/// Owns the main window (profile editor + settings pages) and the Setup window. They are
/// AppKit windows built on demand and torn down when closed, so their SwiftUI view trees (tens of MB) are released instead of being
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

    /// Settings are pages of the main window (sidebar "Settings" group); there is no separate
    /// Settings window. Opens the main window on `page`.
    func showSettings(_ model: AppModel, page: SettingsPage = .general) {
        EditorNav.shared.request = .init(profileID: "", slot: nil, settings: page)
        showMainWindow(model)
        NSApp.activate(ignoringOtherApps: true)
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
        if ProcessInfo.processInfo.environment["CUTPAD_DEBUG"] != nil { try? FileHandle.standardError.write(contentsOf: Data("window opened: \(id)\n".utf8)) }
        open.insert(id)
        NSApp.setActivationPolicy(.regular)
        DispatchQueue.main.async { NSApp.activate(ignoringOtherApps: true) }
    }

    func closed(_ id: String) {
        open.remove(id)
        if open.isEmpty {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                guard self.open.isEmpty else { return }
                NSApp.setActivationPolicy(.accessory)
                // Give focus back, so the next ⌘Q or shortcut goes to the app underneath.
                NSApp.hide(nil)
            }
        }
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
