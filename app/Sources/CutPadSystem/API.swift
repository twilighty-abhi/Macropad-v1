// PUBLIC CONTRACT of CutPadSystem. The CutPad app target codes against exactly these
// signatures. Implementations may change; signatures may only be ADDED to, never changed.
import AppKit
import Foundation
import Combine

/// Key names used in profiles.json (see spec/SPEC.md §2) <-> macOS key codes and symbols.
public enum KeyNames {
    /// Every non-modifier key name the device understands, in a sensible display order.
    public static var allKeyNames: [String] { KeyNamesImpl.allKeyNames }
    /// Modifier names in canonical order: ["CTRL","OPT","SHIFT","CMD"].
    public static var modifierNames: [String] { ["CTRL", "OPT", "SHIFT", "CMD"] }
    /// Media codes for {"type":"media"}.
    public static var mediaCodes: [String] { KeyNamesImpl.mediaCodes }
    /// macOS virtual key code (NSEvent.keyCode) -> spec key name, or nil if unsupported.
    public static func name(forKeyCode code: UInt16) -> String? { KeyNamesImpl.name(forKeyCode: code) }
    /// Modifier flags -> spec modifier names in canonical order.
    public static func modifiers(from flags: NSEvent.ModifierFlags) -> [String] { KeyNamesImpl.modifiers(from: flags) }
    /// Pretty symbol for a name: "CMD"->"⌘", "LEFT_ARROW"->"←", "A"->"A", "SPACE"->"Space".
    public static func symbol(for name: String) -> String { KeyNamesImpl.symbol(for: name) }
    /// Pretty chord, e.g. ["CMD","SHIFT","LEFT_BRACKET"] -> "⇧⌘[" (mac modifier order ⌃⌥⇧⌘).
    public static func chordString(_ keys: [String]) -> String { KeyNamesImpl.chordString(keys) }
}

/// Watches microphone/camera use, debounces it into "in a meeting", finds which browser
/// meeting is open, and controls system mic mute. See spec/SPEC.md §5.
@MainActor
public final class MeetingMonitor: ObservableObject {
    @Published public internal(set) var micInUse = false
    @Published public internal(set) var cameraInUse = false
    @Published public internal(set) var micMuted = false
    /// Debounced: true after 3 s of mic/camera use, false after 8 s without.
    @Published public internal(set) var inMeeting = false
    /// Profile id chosen from settings.meetingUrls / meetingDefault while inMeeting, else nil.
    @Published public internal(set) var meetingProfileId: String?
    /// The matched tab URL host, if any (for display).
    @Published public internal(set) var meetingHost: String?

    /// From settings: host suffix -> profile id, and default profile id.
    public var meetingUrls: [String: String] = [:] { didSet { impl.publish(self) } }
    public var meetingDefault: String = "meet" { didSet { impl.publish(self) } }

    // Meeting bridge (spec §6). All nil/false when no extension reports an active call.
    /// The meeting state comes from the browser extension (not the mic/camera heuristic).
    @Published public internal(set) var meetingViaBridge = false
    /// In-call mic state from the site: true = muted in Meet/Zoom, false = live, nil = unknown/no call.
    @Published public internal(set) var siteMicMuted: Bool?
    /// In-call camera: true = on, false = off, nil = unknown/no call.
    @Published public internal(set) var camOn: Bool?
    /// In-call raised hand: nil = unknown/no call.
    @Published public internal(set) var handUp: Bool?
    /// The attached bridge, if any (see attach(bridge:)).
    public internal(set) var bridge: MeetingBridge?
    /// What the pad's mic label shows: muted if the site mic is off OR the system input is muted.
    public var effectiveMicMuted: Bool { micMuted || siteMicMuted == true }

    let impl = MeetingMonitorImpl()
    public init() {}
    /// Use the browser extension's call state (§6). While a bridge client is connected the
    /// mic/camera heuristic of §5 is ignored. Works whether or not start() was called.
    public func attach(bridge: MeetingBridge) { impl.attach(bridge, self) }
    /// Self-tests: fake camera use (ignored once start() was called).
    public func injectForTesting(cameraInUse: Bool) { impl.injectCamera(cameraInUse, self) }
    public func start() { impl.start(self) }
    public func stop() { impl.stop(self) }
    public func toggleMicMute() { impl.setMicMuted(!micMuted, self) }
    public func setMicMuted(_ muted: Bool) { impl.setMicMuted(muted, self) }
}

/// Executes {"type":"host"} actions. Returns nil on success or a short error message.
public enum HostActionRunner {
    @MainActor
    public static func run(action: String, arg: String?, meeting: MeetingMonitor) async -> String? {
        await HostActionRunnerImpl.run(action: action, arg: arg, meeting: meeting)
    }
    /// `mic_*` route to the active browser call when the bridge has one; `meeting_cam`,
    /// `meeting_hand`, `meeting_leave` need one (else MeetingBridge.noCallError).
    /// The host action names the app should offer in its editor, with human titles.
    public static var catalog: [(id: String, title: String, needsArg: Bool, argHint: String)] {
        HostActionRunnerImpl.catalog
    }
}

/// Browser tab URLs (Chrome-family, Safari, Dia, Arc) via AppleScript. Triggers the
/// macOS Automation permission prompt per browser the first time.
public enum BrowserTabs {
    public static func openTabURLs() async -> [URL] { await BrowserTabsImpl.openTabURLs() }
}
