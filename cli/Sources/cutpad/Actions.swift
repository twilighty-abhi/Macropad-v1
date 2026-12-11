// Friendly syntax for actions: shortcut strings ("cmd+shift+4") → spec §2 key names, media
// names, and the one-line action specs used for knob turns and hold scrubs.
import Foundation

struct UsageError: Error { let message: String }

enum Keys {
    static let modifiers = ["CMD", "OPT", "SHIFT", "CTRL"]

    /// Every key name the device accepts (spec §2), in display order.
    static let all: [String] = {
        var k = modifiers
        k += (UInt8(ascii: "A")...UInt8(ascii: "Z")).map { String(UnicodeScalar($0)) }
        k += digitNames
        k += (1...12).map { "F\($0)" }
        k += ["ENTER", "ESCAPE", "BACKSPACE", "DELETE", "TAB", "SPACE", "MINUS", "EQUALS",
              "LEFT_BRACKET", "RIGHT_BRACKET", "BACKSLASH", "SEMICOLON", "QUOTE", "GRAVE_ACCENT",
              "COMMA", "PERIOD", "FORWARD_SLASH", "LEFT_ARROW", "RIGHT_ARROW", "UP_ARROW",
              "DOWN_ARROW", "HOME", "END", "PAGE_UP", "PAGE_DOWN"]
        return k
    }()
    static let digitNames = ["ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE"]

    /// Friendly spellings → spec names (lowercased keys).
    static let aliases: [String: String] = {
        var a: [String: String] = [
            "cmd": "CMD", "command": "CMD", "gui": "CMD", "super": "CMD", "meta": "CMD", "⌘": "CMD",
            "opt": "OPT", "option": "OPT", "alt": "OPT", "⌥": "OPT",
            "shift": "SHIFT", "⇧": "SHIFT",
            "ctrl": "CTRL", "control": "CTRL", "ctl": "CTRL", "⌃": "CTRL",
            "enter": "ENTER", "return": "ENTER", "ret": "ENTER", "↩": "ENTER",
            "esc": "ESCAPE", "escape": "ESCAPE", "⎋": "ESCAPE",
            "backspace": "BACKSPACE", "bksp": "BACKSPACE", "⌫": "BACKSPACE",
            "delete": "DELETE", "del": "DELETE", "forwarddelete": "DELETE", "fwddelete": "DELETE", "⌦": "DELETE",
            "tab": "TAB", "⇥": "TAB", "space": "SPACE", "spacebar": "SPACE",
            "minus": "MINUS", "-": "MINUS", "dash": "MINUS", "hyphen": "MINUS",
            "equals": "EQUALS", "equal": "EQUALS", "=": "EQUALS",
            "[": "LEFT_BRACKET", "lbracket": "LEFT_BRACKET", "leftbracket": "LEFT_BRACKET",
            "]": "RIGHT_BRACKET", "rbracket": "RIGHT_BRACKET", "rightbracket": "RIGHT_BRACKET",
            "\\": "BACKSLASH", "backslash": "BACKSLASH",
            ";": "SEMICOLON", "semicolon": "SEMICOLON",
            "'": "QUOTE", "quote": "QUOTE", "apostrophe": "QUOTE",
            "`": "GRAVE_ACCENT", "grave": "GRAVE_ACCENT", "backtick": "GRAVE_ACCENT", "backquote": "GRAVE_ACCENT",
            ",": "COMMA", "comma": "COMMA", ".": "PERIOD", "period": "PERIOD", "dot": "PERIOD",
            "/": "FORWARD_SLASH", "slash": "FORWARD_SLASH", "forwardslash": "FORWARD_SLASH",
            "left": "LEFT_ARROW", "right": "RIGHT_ARROW", "up": "UP_ARROW", "down": "DOWN_ARROW",
            "←": "LEFT_ARROW", "→": "RIGHT_ARROW", "↑": "UP_ARROW", "↓": "DOWN_ARROW",
            "home": "HOME", "end": "END", "pageup": "PAGE_UP", "pgup": "PAGE_UP",
            "pagedown": "PAGE_DOWN", "pgdn": "PAGE_DOWN", "pgdown": "PAGE_DOWN",
        ]
        for (i, d) in digitNames.enumerated() { a[String(i)] = d }
        for n in all { a[n.lowercased()] = n; a[n.lowercased().replacingOccurrences(of: "_", with: "")] = n }
        // Spec aliases for modifiers.
        a["command"] = "CMD"; a["option"] = "OPT"; a["control"] = "CTRL"
        return a
    }()

    /// Parses "cmd+shift+4", "ctrl+cmd+q", "opt+v", "space", "f12", "left".
    static func parseShortcut(_ s: String) throws -> [String] {
        var trimmed = s.trimmingCharacters(in: .whitespaces)
        for g in ["⌘", "⇧", "⌥", "⌃"] { trimmed = trimmed.replacingOccurrences(of: g, with: g + "+") }
        guard !trimmed.isEmpty else { throw UsageError(message: "empty shortcut") }
        var tokens: [String] = []
        var cur = ""
        for ch in trimmed {
            if (ch == "+" || ch == " ") && !cur.isEmpty { tokens.append(cur); cur = "" }
            else if ch == "+" && cur.isEmpty && !tokens.isEmpty { continue } // tolerate "cmd + s"
            else if ch != " " { cur.append(ch) }
        }
        if !cur.isEmpty { tokens.append(cur) }
        var mods: [String] = []
        var rest: [String] = []
        for t in tokens {
            guard let name = aliases[t.lowercased()] else {
                throw UsageError(message: "unknown key '\(t)' in shortcut '\(s)'.\n" + validNamesHelp)
            }
            if modifiers.contains(name) { if !mods.contains(name) { mods.append(name) } }
            else if !rest.contains(name) { rest.append(name) }
        }
        let keys = mods + rest
        guard !keys.isEmpty else { throw UsageError(message: "empty shortcut") }
        guard keys.count <= 6 else { throw UsageError(message: "a chord can hold at most 6 keys") }
        return keys
    }

    static var validNamesHelp: String {
        """
        Valid keys: cmd opt shift ctrl, a-z, 0-9, f1-f12, enter esc backspace delete (forward) tab space,
          left right up down home end pageup pagedown, - = [ ] \\ ; ' ` , . / (or minus equals
          left_bracket right_bracket backslash semicolon quote grave comma period slash).
          Join with '+', e.g. "cmd+shift+4", "ctrl+cmd+q", "opt+left".
        """
    }

    static let friendly: [String: String] = {
        var f: [String: String] = [
            "CMD": "cmd", "OPT": "opt", "SHIFT": "shift", "CTRL": "ctrl",
            "LEFT_BRACKET": "[", "RIGHT_BRACKET": "]", "BACKSLASH": "\\", "SEMICOLON": ";", "QUOTE": "'",
            "GRAVE_ACCENT": "`", "COMMA": ",", "PERIOD": ".", "FORWARD_SLASH": "/", "MINUS": "-", "EQUALS": "=",
            "LEFT_ARROW": "left", "RIGHT_ARROW": "right", "UP_ARROW": "up", "DOWN_ARROW": "down",
            "PAGE_UP": "pageup", "PAGE_DOWN": "pagedown", "ESCAPE": "esc",
        ]
        for (i, d) in digitNames.enumerated() { f[d] = String(i) }
        return f
    }()

    static func display(_ keys: [String]) -> String {
        keys.map { friendly[$0] ?? $0.lowercased() }.joined(separator: "+")
    }
}

enum Media {
    static let codes = ["PLAY_PAUSE", "SCAN_NEXT_TRACK", "SCAN_PREVIOUS_TRACK", "STOP", "MUTE",
                        "VOLUME_INCREMENT", "VOLUME_DECREMENT", "BRIGHTNESS_INCREMENT", "BRIGHTNESS_DECREMENT"]
    static let aliases: [String: String] = [
        "play": "PLAY_PAUSE", "pause": "PLAY_PAUSE", "playpause": "PLAY_PAUSE",
        "next": "SCAN_NEXT_TRACK", "nexttrack": "SCAN_NEXT_TRACK",
        "prev": "SCAN_PREVIOUS_TRACK", "previous": "SCAN_PREVIOUS_TRACK", "prevtrack": "SCAN_PREVIOUS_TRACK",
        "previoustrack": "SCAN_PREVIOUS_TRACK",
        "volup": "VOLUME_INCREMENT", "volumeup": "VOLUME_INCREMENT", "vol+": "VOLUME_INCREMENT",
        "voldown": "VOLUME_DECREMENT", "volumedown": "VOLUME_DECREMENT", "vol-": "VOLUME_DECREMENT",
        "brightnessup": "BRIGHTNESS_INCREMENT", "brightup": "BRIGHTNESS_INCREMENT",
        "brightnessdown": "BRIGHTNESS_DECREMENT", "brightdown": "BRIGHTNESS_DECREMENT",
    ]

    static func parse(_ s: String) throws -> String {
        let k = s.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
        if let c = aliases[k] { return c }
        if let c = codes.first(where: { $0.lowercased().replacingOccurrences(of: "_", with: "") == k }) { return c }
        throw UsageError(message: "unknown media code '\(s)'. Valid: play_pause next prev stop mute volume_up "
                         + "volume_down brightness_up brightness_down (or spec names: \(codes.joined(separator: " ")))")
    }
}

enum ActionSpec {
    static let hostActions = ["open_app", "open_url", "shell", "applescript", "shortcut", "mic_toggle", "mic_mute",
                              "mic_unmute", "meeting_cam", "meeting_hand", "meeting_leave", "meeting_screenshot"]

    static func keys(_ k: [String]) -> JSON { .object([("type", "keys"), ("keys", .array(k.map { JSON.string($0) }))]) }
    static func media(_ c: String) -> JSON { .object([("type", "media"), ("code", JSON(c))]) }
    static func text(_ t: String) -> JSON { .object([("type", "text"), ("text", JSON(t))]) }
    static func host(_ a: String, _ arg: String? = nil) -> JSON {
        var o: JSON = .object([("type", "host"), ("action", JSON(a))])
        if let arg = arg { o["arg"] = JSON(arg) }
        return o
    }
    static let none: JSON = .object([("type", "none")])

    static let help = """
        Action specs (knob turns, hold scrubs, --tap, --double, --double-press):
          cmd+shift+4 | keys:cmd+z      key chord          media:volume_up      media key
          text:hello                    type text          open:<bundleID|App>  open an app
          url:https://…                 open a URL         shell:<command>      run in /bin/zsh -lc
          shortcut:<name>               run a Shortcut     applescript:<src>    run AppleScript
          host:mic_toggle               other host action  profile:next|prev|<id>  switch profile
          shuttle:1|-1|0                J/K/L shuttle      none                 do nothing
          '{"type":"keys","keys":["CMD","Z"]}'  raw Action JSON
        """

    /// Parses an action spec. `resolveApp` turns an app name into a bundle ID.
    static func parse(_ raw: String, resolveApp: (String) throws -> String) throws -> JSON {
        let s = raw.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("{") {
            do { return try JSON.parse(s) } catch { throw UsageError(message: "bad action JSON: \(error)") }
        }
        if s.lowercased() == "none" || s.isEmpty { return none }
        if let colon = s.firstIndex(of: ":") {
            let kind = s[..<colon].lowercased()
            let arg = String(s[s.index(after: colon)...])
            switch kind {
            case "keys", "key": return keys(try Keys.parseShortcut(arg))
            case "media": return media(try Media.parse(arg))
            case "text", "type": return text(arg)
            case "open", "app", "open_app": return host("open_app", try resolveApp(arg))
            case "url", "open_url": return host("open_url", arg)
            case "http", "https": return host("open_url", s)
            case "shell", "sh": return host("shell", arg)
            case "shortcut": return host("shortcut", arg)
            case "applescript": return host("applescript", arg)
            case "host":
                let parts = arg.split(separator: ":", maxSplits: 1).map(String.init)
                guard let a = parts.first, hostActions.contains(a) else {
                    throw UsageError(message: "unknown host action '\(arg)'. Valid: \(hostActions.joined(separator: " "))")
                }
                return host(a, parts.count > 1 ? parts[1] : nil)
            case "profile":
                return .object([("type", "profile"), ("to", JSON(arg))])
            case "shuttle":
                guard let n = Int(arg) else { throw UsageError(message: "shuttle step must be 1, -1 or 0") }
                return .object([("type", "shuttle"), ("step", JSON(n))])
            default: break
            }
        }
        return keys(try Keys.parseShortcut(s))
    }

    /// One-line description of an Action JSON.
    static func describe(_ a: JSON?) -> String {
        guard let a = a, !a.isNull else { return "–" }
        switch a["type"]?.string ?? "" {
        case "none": return "–"
        case "keys": return Keys.display(a["keys"]?.array?.compactMap { $0.string } ?? [])
        case "media": return "media " + (a["code"]?.string ?? "?").lowercased()
        case "text": return "type \"" + (a["text"]?.string ?? "") + "\""
        case "shuttle":
            let n = a["step"]?.int ?? 0
            return n == 0 ? "shuttle stop" : "shuttle \(n > 0 ? "+" : "")\(n)"
        case "profile": return "profile → " + (a["to"]?.string ?? "?")
        case "multi":
            return (a["steps"]?.array ?? []).map { describe($0) }.joined(separator: " ; ")
        case "host":
            let act = a["action"]?.string ?? "?"
            let arg = a["arg"]?.string
            switch act {
            case "open_app": return "open " + (arg ?? "?")
            case "open_url": return "url " + (arg ?? "?")
            case "shell": return "shell `" + (arg ?? "") + "`"
            case "shortcut": return "Shortcut \"" + (arg ?? "") + "\""
            case "applescript": return "applescript"
            default: return act + (arg.map { " " + $0 } ?? "")
            }
        default: return a.serialized()
        }
    }
}

extension JSON: ExpressibleByStringLiteral {
    init(stringLiteral value: String) { self = .string(value) }
}

extension JSON: ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral {
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
}
