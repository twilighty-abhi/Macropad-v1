// profiles.json model. Mirrors spec/SPEC.md §2 exactly. Nullable fields are always
// written as explicit `null` so a load/save round trip of the default file is lossless.
// Exception: the optional double-click fields (key `double`/`doubleToast`, knob
// `doublePress`) and profile `enabled` (when true) / `picker` (when "auto") are only written when set, so files (and the pad's copy) that don't use
// them stay byte-identical to before.
import Foundation

// MARK: - Generic JSON (used to preserve unknown action types)

enum JSONValue: Codable, Hashable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let i = try? c.decode(Int.self) { self = .int(i) }
        else if let d = try? c.decode(Double.self) { self = .double(d) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .int(let i): try c.encode(i)
        case .double(let d): try c.encode(d)
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }
}

// MARK: - Action

indirect enum Action: Hashable {
    case none
    case keys([String])
    case media(String)
    case text(String)
    case shuttle(Int)
    case profile(String)
    case multi([Action], delayMs: Int?)
    case host(String, arg: String?)
    /// A type this app doesn't know; kept verbatim so it survives a save.
    case unknown([String: JSONValue])

    var kind: ActionKind {
        switch self {
        case .none, .unknown: return .none
        case .keys: return .keys
        case .media: return .media
        case .text: return .text
        case .shuttle: return .shuttle
        case .profile: return .profile
        case .multi: return .multi
        case .host: return .host
        }
    }

    var isNone: Bool { if case .none = self { return true }; return false }
}

enum ActionKind: String, CaseIterable, Identifiable {
    case none, keys, media, text, shuttle, profile, multi, host
    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "None"
        case .keys: return "Keyboard shortcut"
        case .media: return "Media key"
        case .text: return "Type text"
        case .shuttle: return "Shuttle (J/K/L)"
        case .profile: return "Switch profile"
        case .multi: return "Multi-step"
        case .host: return "Mac action"
        }
    }
    var symbol: String {
        switch self {
        case .none: return "circle.dashed"
        case .keys: return "command"
        case .media: return "playpause"
        case .text: return "character.cursor.ibeam"
        case .shuttle: return "forward"
        case .profile: return "square.stack"
        case .multi: return "list.number"
        case .host: return "macwindow"
        }
    }
    /// A sensible fresh value when the user switches to this type.
    var defaultAction: Action {
        switch self {
        case .none: return .none
        case .keys: return .keys([])
        case .media: return .media("PLAY_PAUSE")
        case .text: return .text("")
        case .shuttle: return .shuttle(1)
        case .profile: return .profile("next")
        case .multi: return .multi([], delayMs: 40)
        case .host: return .host("open_app", arg: "")
        }
    }
}

extension Action: Codable {
    private enum K: String, CodingKey { case type, keys, code, text, step, to, steps, delayMs, action, arg }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: K.self)
        let type = try c.decodeIfPresent(String.self, forKey: .type) ?? "none"
        switch type {
        case "none": self = .none
        case "keys": self = .keys(try c.decodeIfPresent([String].self, forKey: .keys) ?? [])
        case "media": self = .media(try c.decodeIfPresent(String.self, forKey: .code) ?? "")
        case "text": self = .text(try c.decodeIfPresent(String.self, forKey: .text) ?? "")
        case "shuttle": self = .shuttle(try c.decodeIfPresent(Int.self, forKey: .step) ?? 0)
        case "profile": self = .profile(try c.decodeIfPresent(String.self, forKey: .to) ?? "next")
        case "multi":
            self = .multi(try c.decodeIfPresent([Action].self, forKey: .steps) ?? [],
                          delayMs: try c.decodeIfPresent(Int.self, forKey: .delayMs))
        case "host":
            self = .host(try c.decodeIfPresent(String.self, forKey: .action) ?? "",
                         arg: try c.decodeIfPresent(String.self, forKey: .arg))
        default:
            self = .unknown(try [String: JSONValue](from: decoder))
        }
    }

    func encode(to encoder: Encoder) throws {
        if case .unknown(let raw) = self { try raw.encode(to: encoder); return }
        var c = encoder.container(keyedBy: K.self)
        switch self {
        case .none: try c.encode("none", forKey: .type)
        case .keys(let k): try c.encode("keys", forKey: .type); try c.encode(k, forKey: .keys)
        case .media(let m): try c.encode("media", forKey: .type); try c.encode(m, forKey: .code)
        case .text(let t): try c.encode("text", forKey: .type); try c.encode(t, forKey: .text)
        case .shuttle(let s): try c.encode("shuttle", forKey: .type); try c.encode(s, forKey: .step)
        case .profile(let to): try c.encode("profile", forKey: .type); try c.encode(to, forKey: .to)
        case .multi(let steps, let delay):
            try c.encode("multi", forKey: .type)
            try c.encode(steps, forKey: .steps)
            try c.encodeIfPresent(delay, forKey: .delayMs)
        case .host(let a, let arg):
            try c.encode("host", forKey: .type)
            try c.encode(a, forKey: .action)
            try c.encodeIfPresent(arg, forKey: .arg)
        case .unknown: break
        }
    }
}

// MARK: - Settings

struct Settings: Codable, Hashable {
    var brightness: Double = 0.15
    var fastSpinMs: Int = 35
    var knobTapMs: Int = 450
    /// Double-click window: first release → second press (ms). Only keys/knob with a double action wait.
    var doubleTapMs: Int = 300
    var fallbackProfile: String = "desktop"
    var autoMeeting: Bool = true
    var meetingUrls: [String: String] = ["meet.google.com": "meet", "zoom.us": "zoom-web", "app.zoom.us": "zoom-web"]
    var meetingDefault: String = "meet"
    // Screen care (burn-in / power). Seconds of idle; 0 = never.
    var bootAnimation: Bool = true
    var screenDimSec: Int = 30
    var screenSleepSec: Int = 120
    var screenSaver: String = "snake"
    /// What the pad shows while the Mac's display sleeps or the screen is locked (any screenSavers name).
    var macSleepScreen: String = "about"
    var screenOffSec: Int = 1800
    var ledSleep: Bool = true
    /// Knob hold+turn picker: "smart" (current app's profiles + manual ones) or "all".
    var pickerMode: String = "smart"

    static let pickerModes = ["smart", "all"]
    static let screenSavers = ["snake", "bounce", "stars", "life", "matrix", "pong", "lines", "fireworks", "about", "cycle", "off"]
    static let screenDimRange = 0...3600
    static let screenSleepRange = 0...7200
    static let screenOffRange = 0...86400
    static let doubleTapRange = 150...800

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        brightness = try c.decodeIfPresent(Double.self, forKey: .brightness) ?? d.brightness
        fastSpinMs = try c.decodeIfPresent(Int.self, forKey: .fastSpinMs) ?? d.fastSpinMs
        knobTapMs = try c.decodeIfPresent(Int.self, forKey: .knobTapMs) ?? d.knobTapMs
        doubleTapMs = try c.decodeIfPresent(Int.self, forKey: .doubleTapMs) ?? d.doubleTapMs
        fallbackProfile = try c.decodeIfPresent(String.self, forKey: .fallbackProfile) ?? d.fallbackProfile
        autoMeeting = try c.decodeIfPresent(Bool.self, forKey: .autoMeeting) ?? d.autoMeeting
        meetingUrls = try c.decodeIfPresent([String: String].self, forKey: .meetingUrls) ?? d.meetingUrls
        meetingDefault = try c.decodeIfPresent(String.self, forKey: .meetingDefault) ?? d.meetingDefault
        bootAnimation = try c.decodeIfPresent(Bool.self, forKey: .bootAnimation) ?? d.bootAnimation
        screenDimSec = try c.decodeIfPresent(Int.self, forKey: .screenDimSec) ?? d.screenDimSec
        screenSleepSec = try c.decodeIfPresent(Int.self, forKey: .screenSleepSec) ?? d.screenSleepSec
        screenSaver = try c.decodeIfPresent(String.self, forKey: .screenSaver) ?? d.screenSaver
        macSleepScreen = try c.decodeIfPresent(String.self, forKey: .macSleepScreen) ?? d.macSleepScreen
        screenOffSec = try c.decodeIfPresent(Int.self, forKey: .screenOffSec) ?? d.screenOffSec
        ledSleep = try c.decodeIfPresent(Bool.self, forKey: .ledSleep) ?? d.ledSleep
        pickerMode = try c.decodeIfPresent(String.self, forKey: .pickerMode) ?? d.pickerMode
    }
}

// MARK: - Knob / Key / Profile

struct Turn: Codable, Hashable {
    var left: Action = .none
    var right: Action = .none
    var fastLeft: Action? = nil
    var fastRight: Action? = nil
    private enum CodingKeys: String, CodingKey { case left, right, fastLeft, fastRight }

    init(left: Action = .none, right: Action = .none, fastLeft: Action? = nil, fastRight: Action? = nil) {
        self.left = left; self.right = right; self.fastLeft = fastLeft; self.fastRight = fastRight
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        left = try c.decodeIfPresent(Action.self, forKey: .left) ?? .none
        right = try c.decodeIfPresent(Action.self, forKey: .right) ?? .none
        fastLeft = try c.decodeIfPresent(Action.self, forKey: .fastLeft)
        fastRight = try c.decodeIfPresent(Action.self, forKey: .fastRight)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(left, forKey: .left)
        try c.encode(right, forKey: .right)
        try c.encode(fastLeft, forKey: .fastLeft)     // explicit null
        try c.encode(fastRight, forKey: .fastRight)
    }
}

struct Knob: Codable, Hashable {
    var label: String = "VOL"
    var turn = Turn()
    var press: Action = .none
    /// Double-press of the knob button (nil = none; then a press fires at once).
    var doublePress: Action? = nil
    private enum CodingKeys: String, CodingKey { case label, turn, press, doublePress }

    init(label: String = "VOL", turn: Turn = Turn(), press: Action = .none, doublePress: Action? = nil) {
        self.label = label; self.turn = turn; self.press = press; self.doublePress = doublePress
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        turn = try c.decodeIfPresent(Turn.self, forKey: .turn) ?? Turn()
        press = try c.decodeIfPresent(Action.self, forKey: .press) ?? .none
        doublePress = try c.decodeIfPresent(Action.self, forKey: .doublePress)
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(label, forKey: .label)
        try c.encode(turn, forKey: .turn)
        try c.encode(press, forKey: .press)
        try c.encodeIfPresent(doublePress, forKey: .doublePress)   // omitted when unset
    }
}

struct Hold: Codable, Hashable {
    var name: String = "SCRUB"
    var left: Action = .none
    var right: Action = .none
}

enum Bind: String, CaseIterable, Identifiable {
    case mic, cam, speaker, clock
    var id: String { rawValue }
}

struct Key: Codable, Hashable {
    var label: String = ""
    var toast: String = ""
    var tap: Action = .none
    var hold: Hold? = nil
    var confirm: Bool = false
    var bind: String? = nil
    /// Double-click action (nil = none). With one, a single tap waits `doubleTapMs` before firing.
    var double: Action? = nil
    /// Toast for the double click ("" = "<LABEL> X2" on the pad).
    var doubleToast: String = ""
    private enum CodingKeys: String, CodingKey { case label, toast, tap, hold, confirm, bind, double, doubleToast }

    init(label: String = "", toast: String = "", tap: Action = .none, hold: Hold? = nil,
         confirm: Bool = false, bind: String? = nil, double: Action? = nil, doubleToast: String = "") {
        self.label = label; self.toast = toast; self.tap = tap; self.hold = hold
        self.confirm = confirm; self.bind = bind; self.double = double; self.doubleToast = doubleToast
    }

    /// The toast the pad shows for a double click: `doubleToast`, else "<LABEL> X2" cut to 10.
    var effectiveDoubleToast: String {
        if !doubleToast.isEmpty { return doubleToast }
        return String(((label.isEmpty ? "KEY" : label) + " X2").prefix(Limits.toast))
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        toast = try c.decodeIfPresent(String.self, forKey: .toast) ?? ""
        tap = try c.decodeIfPresent(Action.self, forKey: .tap) ?? .none
        hold = try c.decodeIfPresent(Hold.self, forKey: .hold)
        confirm = try c.decodeIfPresent(Bool.self, forKey: .confirm) ?? false
        bind = try c.decodeIfPresent(String.self, forKey: .bind)
        double = try c.decodeIfPresent(Action.self, forKey: .double)
        doubleToast = try c.decodeIfPresent(String.self, forKey: .doubleToast) ?? ""
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(label, forKey: .label)
        try c.encode(toast, forKey: .toast)
        try c.encode(tap, forKey: .tap)
        try c.encode(hold, forKey: .hold)             // explicit null
        try c.encode(confirm, forKey: .confirm)
        try c.encode(bind, forKey: .bind)             // explicit null
        try c.encodeIfPresent(double, forKey: .double)            // omitted when unset
        if !doubleToast.isEmpty { try c.encode(doubleToast, forKey: .doubleToast) }
    }
}

struct Profile: Codable, Hashable, Identifiable {
    /// Stable identity for the UI only (the `id` string is user-editable). Not persisted.
    var uid = UUID()
    var id: String
    var name: String
    var apps: [String] = []
    var color: String = "#FFFFFF"
    var onEnter: Action? = nil
    var knob = Knob()
    var keys: [Key] = Array(repeating: Key(), count: 6)
    /// false = kept on the Mac but not sent to the pad. Only written when false.
    var enabled: Bool = true
    /// When the profile is listed in the knob picker (`Profile.pickerModes`). Only written when not "auto".
    var picker: String = "auto"

    static let pickerModes = ["auto", "always", "app", "never"]

    private enum CodingKeys: String, CodingKey { case id, name, apps, color, onEnter, knob, keys, enabled, picker }

    init(id: String, name: String) { self.id = id; self.name = name }

    /// Makes sure keys 0...5 exist before one is written by index.
    mutating func padKeys() { while keys.count < 6 { keys.append(Key()) } }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? id.uppercased()
        apps = try c.decodeIfPresent([String].self, forKey: .apps) ?? []
        color = try c.decodeIfPresent(String.self, forKey: .color) ?? "#FFFFFF"
        onEnter = try c.decodeIfPresent(Action.self, forKey: .onEnter)
        knob = try c.decodeIfPresent(Knob.self, forKey: .knob) ?? Knob()
        keys = try c.decodeIfPresent([Key].self, forKey: .keys) ?? []
        // Everything indexes keys 0...5 (editor, control API, pad), so a hand-edited or
        // pad-side file with fewer keys is padded here instead of trapping later.
        while keys.count < 6 { keys.append(Key()) }
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        picker = try c.decodeIfPresent(String.self, forKey: .picker) ?? "auto"
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(apps, forKey: .apps)
        try c.encode(color, forKey: .color)
        try c.encode(onEnter, forKey: .onEnter)       // explicit null
        try c.encode(knob, forKey: .knob)
        try c.encode(keys, forKey: .keys)
        if !enabled { try c.encode(enabled, forKey: .enabled) }        // omitted when true
        if picker != "auto" { try c.encode(picker, forKey: .picker) }  // omitted when "auto"
    }

    /// The picker rule after resolving "auto": "always" for manual profiles (no apps), else "app".
    var effectivePicker: String {
        picker == "auto" ? (apps.isEmpty ? "always" : "app") : picker
    }

    /// Content equality ignoring the UI identity.
    func sameContent(as other: Profile) -> Bool {
        var a = self; a.uid = other.uid; return a == other
    }
}

struct ProfilesDoc: Codable, Hashable {
    var version: Int = 1
    var settings = Settings()
    var profiles: [Profile] = []

    init(version: Int = 1, settings: Settings = Settings(), profiles: [Profile] = []) {
        self.version = version; self.settings = settings; self.profiles = profiles
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        settings = try c.decodeIfPresent(Settings.self, forKey: .settings) ?? Settings()
        profiles = try c.decode([Profile].self, forKey: .profiles)
    }

    func profile(id: String) -> Profile? { profiles.first { $0.id == id } }

    /// The copy the pad gets: only enabled profiles, in order. Settings unchanged.
    var padDoc: ProfilesDoc {
        var d = self; d.profiles = profiles.filter(\.enabled); return d
    }
    var enabledCount: Int { profiles.filter(\.enabled).count }
}

// MARK: - Coding

enum ProfileCoding {
    /// Compact form written to the device (no whitespace, stable key order so the bytes
    /// can be compared with what's on the drive).
    static func compact(_ doc: ProfilesDoc) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try e.encode(doc)
    }
    /// Readable form for the Mac copy.
    static func pretty(_ doc: ProfilesDoc) throws -> Data {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try e.encode(doc)
    }
    static func decode(_ data: Data) throws -> ProfilesDoc {
        try JSONDecoder().decode(ProfilesDoc.self, from: data)
    }
    static func compactAction(_ a: Action) -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? e.encode(a)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }
}

// MARK: - Helpers

extension Profile {
    static func blank(id: String, name: String) -> Profile {
        var p = Profile(id: id, name: name)
        p.color = "#00C8FF"
        p.knob = Knob(label: "VOL",
                      turn: Turn(left: .media("VOLUME_DECREMENT"), right: .media("VOLUME_INCREMENT")),
                      press: .media("MUTE"))
        p.keys = (1...6).map { Key(label: "KEY \($0)") }
        return p
    }
}

/// A slot on the device: one of the 6 keys or the knob.
enum Slot: Hashable {
    case key(Int)
    case knob
    var wireName: String {
        switch self { case .key(let i): return String(i); case .knob: return "knob" }
    }
    var title: String {
        switch self { case .key(let i): return "Key B\(i + 1)"; case .knob: return "Knob" }
    }
}
