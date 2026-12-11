// Suggests the OLED label (≤6 chars) and toast (≤10 chars) for an action.
// Output is always uppercase printable ASCII, which is all the pad's font has.
// Known chords become words (⌘Z → UNDO), unknown ones a compact chord ("CMD+S", "^S+4").
import AppKit
import CutPadSystem
import Foundation

enum LabelSuggest {
    static let labelMax = 6
    static let toastMax = 10

    /// Short OLED label (≤6 chars, uppercase ASCII) describing an action.
    static func label(for action: Action) -> String { fit(words(for: action).label, labelMax) }

    /// Toast text (≤10 chars, uppercase ASCII).
    static func toast(for action: Action) -> String { fit(words(for: action).toast, toastMax) }

    // MARK: - Per action type

    private static func words(for action: Action) -> (label: String, toast: String) {
        switch action {
        case .none: return ("", "")
        case .unknown: return ("?", "?")
        case .keys(let keys): return chordWords(keys)
        case .media(let code): return mediaWords[code] ?? (code, code.replacingOccurrences(of: "_", with: " "))
        case .text(let t):
            let first = t.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).first.map(String.init) ?? ""
            if first.isEmpty { return ("TEXT", "TYPE TEXT") }
            return (squeeze(first, labelMax), ascii(t).trimmingCharacters(in: .whitespaces))
        case .shuttle(let s):
            return s < 0 ? ("REV", "SHUTTLE <") : (s > 0 ? ("FWD", "SHUTTLE >") : ("STOP", "STOP"))
        case .profile(let to):
            if to == "next" { return ("PROF>", "NEXT PROF") }
            if to == "prev" { return ("<PROF", "PREV PROF") }
            let name = LibraryProfiles.name(for: to) ?? to
            return (squeeze(name, labelMax), name)
        case .multi(let steps, _):
            // The first step that says something; text steps win ("continue" + Enter → CONTIN).
            let real = steps.filter { !$0.isNone }
            if let t = real.first(where: { if case .text = $0 { return true }; return false }) { return words(for: t) }
            if let s = real.first { return words(for: s) }
            return ("MULTI", "MULTI")
        case .host(let name, let arg):
            return hostWords(name, arg ?? "")
        }
    }

    private static let mediaWords: [String: (String, String)] = [
        "PLAY_PAUSE": ("PLAY", "PLAY/PAUSE"), "SCAN_NEXT_TRACK": ("NEXT", "NEXT TRACK"),
        "SCAN_PREVIOUS_TRACK": ("PREV", "PREV TRACK"), "STOP": ("STOP", "STOP"), "MUTE": ("MUTE", "MUTE"),
        "VOLUME_INCREMENT": ("VOL+", "VOLUME UP"), "VOLUME_DECREMENT": ("VOL-", "VOLUME DN"),
        "BRIGHTNESS_INCREMENT": ("BRT+", "BRIGHT UP"), "BRIGHTNESS_DECREMENT": ("BRT-", "BRIGHT DN"),
    ]

    private static func hostWords(_ name: String, _ arg: String) -> (String, String) {
        let a = arg.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "open_app":
            if a.isEmpty { return ("APP", "OPEN APP") }
            let n = LibraryApps.displayName(for: a)
            return (appLabel(n, bundleID: a), appToast(n))
        case "open_url":
            let stem = urlStem(a)
            if stem.isEmpty { return ("WEB", "OPEN URL") }
            return (squeeze(stem, labelMax), stem)
        case "shell":
            let cmd = a.split(separator: " ").first.map { ($0 as NSString).lastPathComponent } ?? ""
            return cmd.isEmpty ? ("SHELL", "SHELL") : (squeeze(cmd, labelMax), "RUN " + cmd)
        case "applescript": return ("SCRIPT", "SCRIPT")
        case "shortcut": return a.isEmpty ? ("SHCUT", "SHORTCUT") : (squeeze(a, labelMax), a)
        case "mic_toggle": return ("MIC", "MIC")
        case "mic_mute": return ("MICOFF", "MIC OFF")
        case "mic_unmute": return ("MIC ON", "MIC ON")
        case "meeting_cam": return ("CAM", "CAMERA")
        case "meeting_hand": return ("HAND", "HAND")
        case "meeting_leave": return ("LEAVE", "LEAVE")
        case "meeting_screenshot": return ("SHOT", "MEET SHOT")
        default: return (squeeze(name, labelMax), name)
        }
    }

    // MARK: - Chords

    /// Canonical chord key: modifiers in ⌃⌥⇧⌘ order then the other keys, "+"-joined.
    static func chordKey(_ keys: [String]) -> String {
        var mods = Set<String>(), rest: [String] = []
        for k in keys {
            switch k.uppercased() {
            case "CMD", "GUI", "COMMAND": mods.insert("CMD")
            case "OPT", "ALT", "OPTION": mods.insert("OPT")
            case "CTRL", "CONTROL": mods.insert("CTRL")
            case "SHIFT": mods.insert("SHIFT")
            default: rest.append(k.uppercased())
            }
        }
        return (["CTRL", "OPT", "SHIFT", "CMD"].filter { mods.contains($0) } + rest).joined(separator: "+")
    }

    /// Well-known macOS chords → (label, toast).
    static let knownChords: [String: (String, String)] = [
        "CMD+Z": ("UNDO", "UNDO"), "SHIFT+CMD+Z": ("REDO", "REDO"), "CMD+Y": ("REDO", "REDO"),
        "CMD+C": ("COPY", "COPY"), "CMD+X": ("CUT", "CUT"), "CMD+V": ("PASTE", "PASTE"),
        "OPT+SHIFT+CMD+V": ("PLAIN", "PASTE PLN"),
        "CMD+A": ("ALL", "SELECT ALL"), "CMD+S": ("SAVE", "SAVE"), "SHIFT+CMD+S": ("SAVEAS", "SAVE AS"),
        "CMD+F": ("FIND", "FIND"), "CMD+G": ("NEXT", "FIND NEXT"), "SHIFT+CMD+G": ("PREV", "FIND PREV"),
        "CMD+T": ("NEWTAB", "NEW TAB"), "CMD+N": ("NEW", "NEW"), "SHIFT+CMD+N": ("NEWWIN", "NEW WINDOW"),
        "CMD+W": ("CLOSE", "CLOSE TAB"), "SHIFT+CMD+T": ("REOPEN", "REOPEN TAB"),
        "CMD+Q": ("QUIT", "QUIT"), "CMD+H": ("HIDE", "HIDE"), "CMD+M": ("MIN", "MINIMIZE"),
        "CTRL+CMD+F": ("FULL", "FULLSCREEN"), "OPT+CMD+ESCAPE": ("FQUIT", "FORCE QUIT"),
        "CMD+MINUS": ("ZOOM-", "ZOOM OUT"), "CMD+EQUALS": ("ZOOM+", "ZOOM IN"), "CMD+ZERO": ("100%", "ZOOM 100%"),
        "CMD+LEFT_BRACKET": ("BACK", "BACK"), "CMD+RIGHT_BRACKET": ("FWD", "FORWARD"),
        "CMD+L": ("URL", "ADDRESS"), "CMD+R": ("RELOAD", "RELOAD"), "CMD+B": ("BOLD", "BOLD"),
        "CMD+I": ("ITALIC", "ITALIC"), "CMD+P": ("PRINT", "PRINT"),
        "SHIFT+CMD+FOUR": ("SHOT", "AREA SHOT"), "CTRL+SHIFT+CMD+FOUR": ("CLIP", "SHOT>CLIP"),
        "SHIFT+CMD+THREE": ("SCREEN", "FULL SHOT"), "CTRL+SHIFT+CMD+THREE": ("SCR>CB", "SCREEN>CLP"),
        "SHIFT+CMD+FIVE": ("CAPTUR", "CAPTURE"),
        "CMD+SPACE": ("SEARCH", "SPOTLIGHT"), "CMD+TAB": ("SWITCH", "LAST APP"),
        "CTRL+CMD+SPACE": ("EMOJI", "EMOJI"), "CTRL+CMD+Q": ("LOCK", "LOCK"),
        "CTRL+UP_ARROW": ("MCTRL", "MISSION"), "CTRL+DOWN_ARROW": ("APPWIN", "APP WINDOW"),
        "CTRL+LEFT_ARROW": ("SPC<", "SPACE LEFT"), "CTRL+RIGHT_ARROW": ("SPC>", "SPACE RGHT"),
        "F11": ("DESK", "DESKTOP"),
        "CTRL+TAB": ("TAB>", "NEXT TAB"), "CTRL+SHIFT+TAB": ("<TAB", "PREV TAB"),
        "SHIFT+CMD+RIGHT_BRACKET": ("TAB>", "NEXT TAB"), "SHIFT+CMD+LEFT_BRACKET": ("<TAB", "PREV TAB"),
        "SHIFT+CMD+P": ("PALETE", "PALETTE"), "CMD+FORWARD_SLASH": ("CMNT", "COMMENT"),
        "CTRL+GRAVE_ACCENT": ("TERM", "TERMINAL"), "SHIFT+CMD+F": ("SEARCH", "SEARCH"),
        "SHIFT+TAB": ("MODE", "MODE"),
        "SPACE": ("PLAY", "PLAY"), "ENTER": ("ENTER", "ENTER"), "ESCAPE": ("ESC", "ESCAPE"),
        "BACKSPACE": ("DEL", "DELETE"), "DELETE": ("FWDDEL", "FWD DELETE"), "TAB": ("TAB", "TAB"),
        "LEFT_ARROW": ("LEFT", "LEFT"), "RIGHT_ARROW": ("RIGHT", "RIGHT"),
        "UP_ARROW": ("UP", "UP"), "DOWN_ARROW": ("DOWN", "DOWN"),
        "PAGE_UP": ("PG UP", "PAGE UP"), "PAGE_DOWN": ("PG DN", "PAGE DOWN"),
        "HOME": ("HOME", "HOME"), "END": ("END", "END"),
    ]

    private static let modShort = ["CTRL": "^", "OPT": "O", "SHIFT": "S", "CMD": "C"]
    private static let modWord = ["CTRL": "CTL", "OPT": "OPT", "SHIFT": "SFT", "CMD": "CMD"]
    private static let modLong = ["CTRL": "CTRL", "OPT": "OPT", "SHIFT": "SHIFT", "CMD": "CMD"]

    /// Short ASCII for a non-modifier key name.
    static func keyShort(_ k: String) -> String {
        let digits = ["ZERO": "0", "ONE": "1", "TWO": "2", "THREE": "3", "FOUR": "4", "FIVE": "5",
                      "SIX": "6", "SEVEN": "7", "EIGHT": "8", "NINE": "9"]
        if let d = digits[k] { return d }
        let map = ["ENTER": "RET", "ESCAPE": "ESC", "BACKSPACE": "DEL", "DELETE": "FDEL", "TAB": "TAB",
                   "SPACE": "SPC", "MINUS": "-", "EQUALS": "=", "LEFT_BRACKET": "[", "RIGHT_BRACKET": "]",
                   "BACKSLASH": "\\", "SEMICOLON": ";", "QUOTE": "'", "GRAVE_ACCENT": "`", "COMMA": ",",
                   "PERIOD": ".", "FORWARD_SLASH": "/", "LEFT_ARROW": "<", "RIGHT_ARROW": ">",
                   "UP_ARROW": "UP", "DOWN_ARROW": "DN", "HOME": "HOME", "END": "END",
                   "PAGE_UP": "PGUP", "PAGE_DOWN": "PGDN"]
        return map[k] ?? k
    }

    private static func chordWords(_ keys: [String]) -> (String, String) {
        if keys.isEmpty { return ("KEYS", "KEYS") }
        let ck = chordKey(keys)
        if let w = knownChords[ck] { return w }
        let parts = ck.split(separator: "+").map(String.init)
        let mods = parts.filter { modShort[$0] != nil }
        let rest = parts.filter { modShort[$0] == nil }.map(keyShort)
        let restStr = rest.joined(separator: " ")
        if mods.isEmpty {
            // A plain key: show it ("M", "F12", "1"); toast spells the key.
            return (restStr, rest.joined(separator: " "))
        }
        let single = mods.count == 1
        let label = single ? "\(modWord[mods[0]]!)+\(restStr)" : mods.compactMap { modShort[$0] }.joined() + "+" + restStr
        let longToast = mods.compactMap { modLong[$0] }.joined(separator: "+") + "+" + restStr
        let toast = longToast.count <= toastMax ? longToast
            : mods.compactMap { modWord[$0] }.joined(separator: "+") + "+" + restStr
        return (label.count <= labelMax ? label : mods.compactMap { modShort[$0] }.joined() + "+" + restStr,
                toast.count <= toastMax ? toast : label)
    }

    // MARK: - Names

    /// Hand-made short names for apps whose generic squeeze reads badly.
    static let appOverrides: [String: String] = [
        "com.microsoft.VSCode": "VSCODE", "com.blackmagic-design.DaVinciResolve": "RESOLV",
        "com.apple.Terminal": "TERM", "com.apple.MobileSMS": "MSGS", "com.apple.iCal": "CAL",
        "com.apple.systempreferences": "SETTNG", "com.apple.ActivityMonitor": "ACTMON",
        "com.apple.FaceTime": "FACETM", "com.apple.Preview": "PREVW", "com.apple.calculator": "CALC",
        "com.apple.reminders": "REMIND", "com.apple.AppStore": "STORE", "com.apple.TextEdit": "TEXTED",
        "com.apple.iMovieApp": "IMOVIE", "com.apple.dt.Xcode": "XCODE", "com.apple.FinalCut": "FCPX",
        "com.apple.ScreenSharing": "SCRSHR", "com.apple.screenshot.launcher": "SHOT",
        "com.google.Chrome": "CHROME", "com.spotify.client": "SPOTFY", "com.hnc.Discord": "DISCRD",
        "org.darktable": "DARKTB", "md.obsidian": "NOTES", "com.anthropic.claudefordesktop": "CLAUDE",
        "com.openai.chat": "GPT", "us.zoom.xos": "ZOOM", "com.tinyspeck.slackmacgap": "SLACK",
        "company.thebrowser.Browser": "ARC", "company.thebrowser.dia": "DIA", "com.t3tools.t3code": "T3",
        "com.microsoft.teams2": "TEAMS", "com.microsoft.Word": "WORD", "com.microsoft.Excel": "EXCEL",
        "com.microsoft.Powerpoint": "PPT", "com.apple.Photos": "PHOTOS", "com.apple.mail": "MAIL",
        "com.apple.Music": "MUSIC", "com.apple.Safari": "SAFARI", "com.apple.Notes": "NOTES",
        "com.apple.finder": "FINDER", "com.apple.Maps": "MAPS", "com.apple.shortcuts": "SHCUTS",
        "com.apple.QuickTimePlayerX": "QTIME", "com.apple.Passwords": "PASSWD",
    ]

    /// Vendor words that say nothing on a 6-char key.
    private static let vendorWords: Set<String> = ["MICROSOFT", "ADOBE", "GOOGLE", "APPLE", "DAVINCI",
                                                    "AFFINITY", "JETBRAINS", "BLACKMAGIC", "THE"]
    /// Generic trailing words dropped from multi-word app names ("Disk Utility" → DISK).
    private static let genericWords: Set<String> = ["UTILITY", "ASSISTANT", "SETUP", "CENTER", "APP", "LITE",
                                                     "BETA", "PLAYER", "DESKTOP", "FOR", "MAC", "MACOS"]

    /// Name words worth keeping: ASCII, no "(Beta)", no vendor/generic words when others remain.
    private static func nameWords(_ name: String) -> [String] {
        let noParens = name.replacingOccurrences(of: "\\s*\\([^)]*\\)", with: "", options: .regularExpression)
        let words = ascii(noParens).uppercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        var kept = words.count > 1 ? words.filter { !vendorWords.contains($0) } : words
        if kept.isEmpty { kept = words }
        let lean = kept.count > 1 ? kept.filter { !genericWords.contains($0) } : kept
        return lean.isEmpty ? kept : lean
    }

    /// App label: override table, else `squeeze` of the name without vendor/generic words.
    static func appLabel(_ name: String, bundleID: String? = nil) -> String {
        if let b = bundleID, let o = appOverrides[b] { return o }
        return squeezeWords(nameWords(name), labelMax)
    }

    /// App toast (≤10): the whole name if it fits, else leading words that fit, else squeezed.
    static func appToast(_ name: String) -> String {
        let full = fit(name.replacingOccurrences(of: "\\s*\\([^)]*\\)", with: "", options: .regularExpression), 100)
        if full.count <= toastMax { return full }
        let words = nameWords(name)
        var out = ""
        for w in words {
            let next = out.isEmpty ? w : out + " " + w
            if next.count > toastMax { break }
            out = next
        }
        return out.isEmpty ? squeezeWords(words, toastMax) : out
    }

    /// Fits free text into `max` chars: joins short words, else initials + last word,
    /// else truncates (a single long word keeps its start: "RESOLVE" → "RESOLV").
    static func squeeze(_ s: String, _ max: Int) -> String {
        let words = ascii(s).uppercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return squeezeWords(words, max)
    }

    private static func squeezeWords(_ words: [String], _ max: Int) -> String {
        guard !words.isEmpty else { return "" }
        let joined = words.joined()
        if joined.count <= max { return joined }
        if words.count > 1 {
            // "VISUAL STUDIO CODE" → "VS" + "CODE"
            let initials = words.dropLast().compactMap(\.first).map(String.init).joined()
            if (initials + words.last!).count <= max { return initials + words.last! }
            // Otherwise the most distinctive (longest) word.
            let longest = words.max { $0.count < $1.count }!
            return squeezeWord(longest, max)
        }
        return squeezeWord(joined, max)
    }

    /// One long word: drop inner vowels when that keeps it readable, else truncate.
    private static func squeezeWord(_ w: String, _ max: Int) -> String {
        if w.count <= max { return w }
        if w.count - max <= 2 { return String(w.prefix(max)) }
        let chars = Array(w)
        var out = [chars[0]]
        for c in chars.dropFirst() where !"AEIOU".contains(c) { out.append(c) }
        // Collapse doubled letters ("MSSGS" → "MSGS").
        var dedup: [Character] = []
        for c in out where dedup.last != c { dedup.append(c) }
        return String(String(dedup).prefix(max))
    }

    /// "https://www.youtube.com/x" → "YOUTUBE"; "mail.google.com" → "MAIL"; "meet.new" → "MEET";
    /// "" when there is no host yet ("https://").
    static func urlStem(_ s: String) -> String {
        let withScheme = s.contains("://") ? s : "https://" + s
        guard let host = URL(string: withScheme)?.host?.lowercased(), !host.isEmpty else { return "" }
        var parts = host.split(separator: ".").map(String.init)
        if parts.first == "www" || parts.first == "m" { parts.removeFirst() }
        if parts.count >= 3, ["google", "apple", "microsoft", "zoom", "live"].contains(parts[parts.count - 2]) {
            return parts[0].uppercased()       // mail.google.com → MAIL
        }
        let stem = parts.count >= 2 ? parts[parts.count - 2] : (parts.first ?? host)
        return stem.uppercased()
    }

    // MARK: - ASCII

    /// Uppercase printable ASCII (accents folded, others dropped), trimmed to `max`.
    static func fit(_ s: String, _ max: Int) -> String {
        let up = ascii(s).uppercased()
        let clean = String(up.unicodeScalars.filter { $0.value >= 0x20 && $0.value < 0x7F }.map(Character.init))
        return String(clean.trimmingCharacters(in: .whitespaces).prefix(max)).trimmingCharacters(in: .whitespaces)
    }

    static func ascii(_ s: String) -> String {
        let folded = s.applyingTransform(.toLatin, reverse: false)?
            .folding(options: [.diacriticInsensitive, .widthInsensitive], locale: .init(identifier: "en_US")) ?? s
        return String(folded.unicodeScalars.filter { $0.isASCII }.map(Character.init))
    }
}
