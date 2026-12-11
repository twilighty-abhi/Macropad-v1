// Spec key names (spec/SPEC.md §2) <-> macOS virtual key codes (Carbon kVK_*) and symbols.
import AppKit
import Carbon.HIToolbox

enum KeyNamesImpl {
    /// Canonical (name, kVK code) table, in display order. One code per name.
    static let table: [(String, Int)] = [
        ("A", kVK_ANSI_A), ("B", kVK_ANSI_B), ("C", kVK_ANSI_C), ("D", kVK_ANSI_D),
        ("E", kVK_ANSI_E), ("F", kVK_ANSI_F), ("G", kVK_ANSI_G), ("H", kVK_ANSI_H),
        ("I", kVK_ANSI_I), ("J", kVK_ANSI_J), ("K", kVK_ANSI_K), ("L", kVK_ANSI_L),
        ("M", kVK_ANSI_M), ("N", kVK_ANSI_N), ("O", kVK_ANSI_O), ("P", kVK_ANSI_P),
        ("Q", kVK_ANSI_Q), ("R", kVK_ANSI_R), ("S", kVK_ANSI_S), ("T", kVK_ANSI_T),
        ("U", kVK_ANSI_U), ("V", kVK_ANSI_V), ("W", kVK_ANSI_W), ("X", kVK_ANSI_X),
        ("Y", kVK_ANSI_Y), ("Z", kVK_ANSI_Z),
        ("ONE", kVK_ANSI_1), ("TWO", kVK_ANSI_2), ("THREE", kVK_ANSI_3), ("FOUR", kVK_ANSI_4),
        ("FIVE", kVK_ANSI_5), ("SIX", kVK_ANSI_6), ("SEVEN", kVK_ANSI_7), ("EIGHT", kVK_ANSI_8),
        ("NINE", kVK_ANSI_9), ("ZERO", kVK_ANSI_0),
        ("F1", kVK_F1), ("F2", kVK_F2), ("F3", kVK_F3), ("F4", kVK_F4),
        ("F5", kVK_F5), ("F6", kVK_F6), ("F7", kVK_F7), ("F8", kVK_F8),
        ("F9", kVK_F9), ("F10", kVK_F10), ("F11", kVK_F11), ("F12", kVK_F12),
        ("ENTER", kVK_Return), ("ESCAPE", kVK_Escape), ("BACKSPACE", kVK_Delete),
        ("DELETE", kVK_ForwardDelete), ("TAB", kVK_Tab), ("SPACE", kVK_Space),
        ("MINUS", kVK_ANSI_Minus), ("EQUALS", kVK_ANSI_Equal),
        ("LEFT_BRACKET", kVK_ANSI_LeftBracket), ("RIGHT_BRACKET", kVK_ANSI_RightBracket),
        ("BACKSLASH", kVK_ANSI_Backslash), ("SEMICOLON", kVK_ANSI_Semicolon),
        ("QUOTE", kVK_ANSI_Quote), ("GRAVE_ACCENT", kVK_ANSI_Grave),
        ("COMMA", kVK_ANSI_Comma), ("PERIOD", kVK_ANSI_Period), ("FORWARD_SLASH", kVK_ANSI_Slash),
        ("LEFT_ARROW", kVK_LeftArrow), ("RIGHT_ARROW", kVK_RightArrow),
        ("UP_ARROW", kVK_UpArrow), ("DOWN_ARROW", kVK_DownArrow),
        ("HOME", kVK_Home), ("END", kVK_End), ("PAGE_UP", kVK_PageUp), ("PAGE_DOWN", kVK_PageDown),
    ]

    static let allKeyNames: [String] = table.map { $0.0 }

    static let mediaCodes: [String] = [
        "PLAY_PAUSE", "SCAN_NEXT_TRACK", "SCAN_PREVIOUS_TRACK", "STOP", "MUTE",
        "VOLUME_INCREMENT", "VOLUME_DECREMENT", "BRIGHTNESS_INCREMENT", "BRIGHTNESS_DECREMENT",
    ]

    /// Extra codes that map onto an existing name (keypad keys, ISO section key).
    static let aliasCodes: [Int: String] = [
        kVK_ANSI_KeypadEnter: "ENTER",
        kVK_ANSI_Keypad0: "ZERO", kVK_ANSI_Keypad1: "ONE", kVK_ANSI_Keypad2: "TWO",
        kVK_ANSI_Keypad3: "THREE", kVK_ANSI_Keypad4: "FOUR", kVK_ANSI_Keypad5: "FIVE",
        kVK_ANSI_Keypad6: "SIX", kVK_ANSI_Keypad7: "SEVEN", kVK_ANSI_Keypad8: "EIGHT",
        kVK_ANSI_Keypad9: "NINE",
        kVK_ANSI_KeypadMinus: "MINUS", kVK_ANSI_KeypadEquals: "EQUALS",
        kVK_ANSI_KeypadDecimal: "PERIOD", kVK_ANSI_KeypadDivide: "FORWARD_SLASH",
    ]

    static let codeToName: [UInt16: String] = {
        var m: [UInt16: String] = [:]
        for (code, name) in aliasCodes { m[UInt16(code)] = name }
        for (name, code) in table { m[UInt16(code)] = name }
        return m
    }()

    static let nameToCode: [String: UInt16] = {
        var m: [String: UInt16] = [:]
        for (name, code) in table { m[name] = UInt16(code) }
        return m
    }()

    static func name(forKeyCode code: UInt16) -> String? { codeToName[code] }

    static func keyCode(for name: String) -> UInt16? { nameToCode[name.uppercased()] }

    static func modifiers(from flags: NSEvent.ModifierFlags) -> [String] {
        let f = flags.intersection(.deviceIndependentFlagsMask)
        var out: [String] = []
        if f.contains(.control) { out.append("CTRL") }
        if f.contains(.option) { out.append("OPT") }
        if f.contains(.shift) { out.append("SHIFT") }
        if f.contains(.command) { out.append("CMD") }
        return out
    }

    /// Canonical modifier name for a modifier or alias, else nil.
    static func canonicalModifier(_ name: String) -> String? {
        switch name.uppercased() {
        case "CMD", "GUI", "COMMAND": return "CMD"
        case "OPT", "ALT", "OPTION": return "OPT"
        case "SHIFT": return "SHIFT"
        case "CTRL", "CONTROL": return "CTRL"
        default: return nil
        }
    }

    static let symbols: [String: String] = [
        "CTRL": "⌃", "OPT": "⌥", "SHIFT": "⇧", "CMD": "⌘",
        "ONE": "1", "TWO": "2", "THREE": "3", "FOUR": "4", "FIVE": "5",
        "SIX": "6", "SEVEN": "7", "EIGHT": "8", "NINE": "9", "ZERO": "0",
        "ENTER": "⏎", "ESCAPE": "⎋", "BACKSPACE": "⌫", "DELETE": "⌦", "TAB": "⇥",
        "SPACE": "Space",
        "MINUS": "-", "EQUALS": "=", "LEFT_BRACKET": "[", "RIGHT_BRACKET": "]",
        "BACKSLASH": "\\", "SEMICOLON": ";", "QUOTE": "'", "GRAVE_ACCENT": "`",
        "COMMA": ",", "PERIOD": ".", "FORWARD_SLASH": "/",
        "LEFT_ARROW": "←", "RIGHT_ARROW": "→", "UP_ARROW": "↑", "DOWN_ARROW": "↓",
        "HOME": "↖", "END": "↘", "PAGE_UP": "⇞", "PAGE_DOWN": "⇟",
        // media codes
        "PLAY_PAUSE": "⏯", "SCAN_NEXT_TRACK": "⏭", "SCAN_PREVIOUS_TRACK": "⏮", "STOP": "⏹",
        "MUTE": "🔇", "VOLUME_INCREMENT": "🔊", "VOLUME_DECREMENT": "🔉",
        "BRIGHTNESS_INCREMENT": "🔆", "BRIGHTNESS_DECREMENT": "🔅",
    ]

    static func symbol(for name: String) -> String {
        let up = name.uppercased()
        if let mod = canonicalModifier(up) { return symbols[mod]! }
        return symbols[up] ?? name
    }

    static let modifierOrder = ["CTRL", "OPT", "SHIFT", "CMD"]

    static func chordString(_ keys: [String]) -> String {
        var mods = Set<String>()
        var rest: [String] = []
        for k in keys {
            if let m = canonicalModifier(k) { mods.insert(m) } else { rest.append(symbol(for: k)) }
        }
        let modStr = modifierOrder.filter { mods.contains($0) }.map { symbols[$0]! }.joined()
        return modStr + rest.joined(separator: " ")
    }
}

// ADDED public API (not in the original contract).
public extension KeyNames {
    /// Spec key name -> macOS virtual key code (inverse of name(forKeyCode:)), or nil.
    static func keyCode(for name: String) -> UInt16? { KeyNamesImpl.keyCode(for: name) }
}
