// The action library's content: key presets (by PresetCategory), knob presets and profile
// templates. Static presets are proven actions (many from spec/profiles.default.json);
// dynamic ones are "app:<bundleID>" (installed apps, scanned once in the background) and
// "profile:<id>" (profiles in the store, see LibraryProfiles).
import AppKit
import CutPadSystem
import Foundation

enum PresetLibrary {
    static func build() -> (keys: [KeyPreset], knobs: [KnobPreset], templates: [ProfileTemplate]) {
        var keys = staticKeys
        keys += profilePresets()
        if let apps = LibraryApps.cached {
            keys += apps.map(appPreset)
        } else {
            // First build: scan in the background, then rebuild the shared catalog.
            LibraryApps.ensureScanned { PresetCatalog.shared.reload() }
        }
        return (keys, knobs, templates)
    }

    /// Presets made on demand: "app:<bundleID>" and "profile:<id>".
    static func dynamicKeyPreset(id: String) -> KeyPreset? {
        if id.hasPrefix("app:") {
            let bid = String(id.dropFirst(4))
            guard !bid.isEmpty else { return nil }
            if let a = LibraryApps.app(bundleID: bid) { return appPreset(a) }
            return appPreset(LibraryApp(bundleID: bid, name: LibraryApps.displayName(for: bid), path: ""))
        }
        if id.hasPrefix("profile:") {
            let pid = String(id.dropFirst(8))
            guard !pid.isEmpty else { return nil }
            return profilePreset(id: pid, name: LibraryProfiles.name(for: pid) ?? pid.uppercased())
        }
        return staticByID[id]
    }

    // MARK: - Dynamic

    static func appPreset(_ a: LibraryApp) -> KeyPreset {
        let tap = Action.host("open_app", arg: a.bundleID)
        return KeyPreset(id: "app:\(a.bundleID)", category: "Apps", title: a.name, symbol: "app.dashed",
                         key: Key(label: LabelSuggest.label(for: tap), toast: LabelSuggest.appToast(a.name), tap: tap),
                         subtitle: "Opens \(a.name)", keywords: ["open", "launch", "app", a.bundleID])
    }

    static func profilePreset(id: String, name: String) -> KeyPreset {
        let tap = Action.profile(id)
        return KeyPreset(id: "profile:\(id)", category: "Pad", title: "Go to \(name)", symbol: "square.stack",
                         key: Key(label: LabelSuggest.squeeze(name, LabelSuggest.labelMax),
                                  toast: LabelSuggest.fit(name, LabelSuggest.toastMax), tap: tap),
                         subtitle: "Switch the pad to \(name)", keywords: ["profile", "switch", "page", id])
    }

    private static func profilePresets() -> [KeyPreset] {
        LibraryProfiles.list.map { profilePreset(id: $0.id, name: $0.name) }
    }

    // MARK: - Builders

    private static func K(_ k: String...) -> Action { .keys(k) }
    private static func scrub(_ name: String, _ l: Action, _ r: Action) -> Hold { Hold(name: name, left: l, right: r) }
    private static let history = Hold(name: "HISTORY", left: .keys(["CMD", "Z"]), right: .keys(["CMD", "SHIFT", "Z"]))
    private static let zoomHold = Hold(name: "ZOOM", left: .keys(["CMD", "MINUS"]), right: .keys(["CMD", "EQUALS"]))
    private static let volHold = Hold(name: "VOLUME", left: .media("VOLUME_DECREMENT"), right: .media("VOLUME_INCREMENT"))
    private static let tabsHold = Hold(name: "TABS", left: .keys(["CTRL", "SHIFT", "TAB"]), right: .keys(["CTRL", "TAB"]))

    /// Subtitle for an action: the chord, what it types, or the site/app it opens.
    static func describe(_ a: Action) -> String {
        switch a {
        case .keys(let k): return KeyNames.chordString(k)
        case .media: return "Media key · works in any app"
        case .text(let t): return t.isEmpty ? "Types text you choose" : "Types “\(t)”"
        case .multi(let steps, _): return steps.map(describe).joined(separator: " → ")
        case .host("open_url", let arg): return (arg ?? "").replacingOccurrences(of: "https://", with: "")
        case .host("shortcut", let arg): return arg.map { "Runs Shortcut “\($0)”" } ?? "Runs a Shortcut"
        case .host("shell", let arg): return arg.map { "$ \($0)" } ?? "Runs a command"
        default: return actionSummary(a)
        }
    }

    private static func p(_ id: String, _ cat: String, _ title: String, _ sym: String,
                          _ label: String, _ toast: String, _ tap: Action, hold: Hold? = nil,
                          confirm: Bool = false, bind: String? = nil, sub: String? = nil, kw: [String] = []) -> KeyPreset {
        KeyPreset(id: id, category: cat, title: title, symbol: sym,
                  key: Key(label: label, toast: toast, tap: tap, hold: hold, confirm: confirm, bind: bind),
                  subtitle: sub ?? describe(tap) + (hold.map { " · hold+turn: \($0.name.lowercased())" } ?? ""),
                  keywords: kw)
    }

    // MARK: - Static key presets

    static let staticKeys: [KeyPreset] = media + system + screenshots + apps + web + editing + meetings
        + video + photo + code + text + pad
    private static let staticByID: [String: KeyPreset] = Dictionary(staticKeys.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })

    private static let media: [KeyPreset] = { let c = "Media"; return [
        p("media.playpause", c, "Play / Pause", "playpause.fill", "PLAY", "PLAY/PAUSE", .media("PLAY_PAUSE"),
          hold: scrub("TRACKS", .media("SCAN_PREVIOUS_TRACK"), .media("SCAN_NEXT_TRACK")), kw: ["music", "spotify", "pause"]),
        p("media.next", c, "Next Track", "forward.end.fill", "NEXT", "NEXT TRACK", .media("SCAN_NEXT_TRACK"), kw: ["skip", "music"]),
        p("media.prev", c, "Previous Track", "backward.end.fill", "PREV", "PREV TRACK", .media("SCAN_PREVIOUS_TRACK"), kw: ["back", "music"]),
        p("media.stop", c, "Stop", "stop.fill", "STOP", "STOP", .media("STOP")),
        p("media.mute", c, "Mute Sound", "speaker.slash.fill", "MUTE", "MUTE", .media("MUTE"), hold: volHold, bind: "speaker",
          kw: ["volume", "speaker", "silence"]),
        p("media.volup", c, "Volume Up", "speaker.wave.3.fill", "VOL+", "VOLUME UP", .media("VOLUME_INCREMENT"), kw: ["louder", "sound"]),
        p("media.voldown", c, "Volume Down", "speaker.wave.1.fill", "VOL-", "VOLUME DN", .media("VOLUME_DECREMENT"), kw: ["quieter", "sound"]),
        p("media.brightness", c, "Brightness", "sun.max.fill", "BRIGHT", "BRIGHTNESS", .media("BRIGHTNESS_INCREMENT"),
          hold: scrub("BRIGHT", .media("BRIGHTNESS_DECREMENT"), .media("BRIGHTNESS_INCREMENT")), kw: ["screen", "display"]),
        p("media.brightup", c, "Brightness Up", "sun.max", "BRT+", "BRIGHT UP", .media("BRIGHTNESS_INCREMENT"), kw: ["screen", "display"]),
        p("media.brightdown", c, "Brightness Down", "sun.min", "BRT-", "BRIGHT DN", .media("BRIGHTNESS_DECREMENT"), kw: ["screen", "display"]),
        p("media.space", c, "Play / Pause in App (Space)", "playpause", "PLAY", "PLAY", K("SPACE"),
          kw: ["video", "youtube", "player", "space"]),
    ] }()

    private static let system: [KeyPreset] = { let c = "System"; return [
        p("sys.mission", c, "Mission Control", "rectangle.3.group", "MCTRL", "MISSION", K("CTRL", "UP_ARROW"),
          hold: scrub("SPACES", K("CTRL", "LEFT_ARROW"), K("CTRL", "RIGHT_ARROW")), kw: ["expose", "windows", "spaces"]),
        p("sys.spaces", c, "Spaces (hold + turn)", "rectangle.on.rectangle", "SPACES", "MISSION", K("CTRL", "UP_ARROW"),
          hold: scrub("SPACES", K("CTRL", "LEFT_ARROW"), K("CTRL", "RIGHT_ARROW")),
          sub: "Tap: Mission Control · hold + turn: move between Spaces", kw: ["desktop", "switch"]),
        p("sys.spaceleft", c, "Space Left", "arrow.left.square", "SPC<", "SPACE LEFT", K("CTRL", "LEFT_ARROW"), kw: ["desktop"]),
        p("sys.spaceright", c, "Space Right", "arrow.right.square", "SPC>", "SPACE RGHT", K("CTRL", "RIGHT_ARROW"), kw: ["desktop"]),
        p("sys.appwindows", c, "App Windows", "macwindow.on.rectangle", "APPWIN", "APP WINDOW", K("CTRL", "DOWN_ARROW"), kw: ["expose"]),
        p("sys.desktop", c, "Show Desktop", "menubar.dock.rectangle", "DESK", "DESKTOP", K("F11"), kw: ["hide windows"]),
        p("sys.lock", c, "Lock Screen", "lock.fill", "LOCK", "LOCK", K("CTRL", "CMD", "Q"), kw: ["security", "away"]),
        p("sys.sleepdisplay", c, "Sleep Display", "display", "SLEEP", "SLEEP", .host("shell", arg: "pmset displaysleepnow"),
          sub: "Turns the screen off (pmset displaysleepnow)", kw: ["screen", "off", "monitor"]),
        p("sys.spotlight", c, "Spotlight", "magnifyingglass", "SEARCH", "SPOTLIGHT", K("CMD", "SPACE"), kw: ["search", "launcher"]),
        p("sys.appswitch", c, "Switch to Last App", "square.stack.3d.up", "SWITCH", "LAST APP", K("CMD", "TAB"),
          kw: ["app switcher", "cmd tab"]),
        p("sys.emoji", c, "Emoji & Symbols", "face.smiling", "EMOJI", "EMOJI", K("CTRL", "CMD", "SPACE"), kw: ["character viewer"]),
        p("sys.dnd", c, "Do Not Disturb", "moon.fill", "DND", "FOCUS", .host("shortcut", arg: "Toggle Do Not Disturb"),
          sub: "Runs Shortcut “Toggle Do Not Disturb” (make it in Shortcuts with Set Focus)", kw: ["focus", "notifications", "quiet"]),
        p("sys.fullscreen", c, "Full Screen", "arrow.up.left.and.arrow.down.right", "FULL", "FULLSCREEN", K("CTRL", "CMD", "F"),
          kw: ["window", "maximize"]),
        p("sys.minimize", c, "Minimize Window", "minus.square", "MIN", "MINIMIZE", K("CMD", "M"), kw: ["window", "dock"]),
        p("sys.hide", c, "Hide App", "eye.slash", "HIDE", "HIDE", K("CMD", "H")),
        p("sys.quit", c, "Quit App (press twice)", "xmark.circle", "QUIT", "QUIT", K("CMD", "Q"), confirm: true, kw: ["close", "exit"]),
        p("sys.forcequit", c, "Force Quit…", "xmark.octagon", "FQUIT", "FORCE QUIT", K("OPT", "CMD", "ESCAPE"), kw: ["kill", "frozen"]),
        p("sys.settings", c, "System Settings", "gearshape.fill", "SETTNG", "SETTINGS", .host("open_app", arg: "com.apple.systempreferences"),
          sub: "Opens System Settings", kw: ["preferences"]),
        p("sys.clock", c, "Clock", "clock", "CLOCK", "CLOCK", .none, bind: "clock",
          sub: "Shows the time on the key (set by the Mac app)", kw: ["time"]),
    ] }()

    private static let screenshots: [KeyPreset] = { let c = "Screenshots"; return [
        p("shot.area", c, "Area to File", "camera.viewfinder", "SHOT", "AREA SHOT", K("CMD", "SHIFT", "FOUR"),
          kw: ["screenshot", "capture", "selection"]),
        p("shot.areaclip", c, "Area to Clipboard", "doc.on.clipboard", "CLIP", "SHOT>CLIP", K("CTRL", "CMD", "SHIFT", "FOUR"),
          kw: ["screenshot", "capture", "copy"]),
        p("shot.window", c, "Window to File", "macwindow", "WINSHT", "WINDOW", .multi([K("CMD", "SHIFT", "FOUR"), K("SPACE")], delayMs: 250),
          sub: "⇧⌘4 then Space — click the window", kw: ["screenshot", "capture"]),
        p("shot.windowclip", c, "Window to Clipboard", "macwindow.badge.plus", "WIN>CB", "WIN>CLIP",
          .multi([K("CTRL", "CMD", "SHIFT", "FOUR"), K("SPACE")], delayMs: 250),
          sub: "⌃⇧⌘4 then Space — click the window", kw: ["screenshot", "capture", "copy"]),
        p("shot.full", c, "Full Screen to File", "display", "SCREEN", "FULL SHOT", K("CMD", "SHIFT", "THREE"), kw: ["screenshot", "capture"]),
        p("shot.fullclip", c, "Full Screen to Clipboard", "display.and.arrow.down", "SCR>CB", "SCREEN>CLP", K("CTRL", "CMD", "SHIFT", "THREE"),
          kw: ["screenshot", "capture", "copy"]),
        p("shot.panel", c, "Screenshot Panel", "camera.aperture", "CAPTUR", "CAPTURE", K("CMD", "SHIFT", "FIVE"),
          kw: ["screenshot", "options"]),
        p("shot.record", c, "Screen Recording", "record.circle", "REC", "RECORD", K("CMD", "SHIFT", "FIVE"),
          sub: "⇧⌘5 panel — pick Record", kw: ["video", "capture", "screencast"]),
    ] }()

    private static let apps: [KeyPreset] = [
        p("app.choose", "Apps", "Open App…", "app.badge", "APP", "OPEN APP", .host("open_app", arg: ""),
          sub: "Pick any app in the editor", kw: ["launch", "application"]),
    ]

    private static let web: [KeyPreset] = { let c = "Web"; return [
        p("web.open", c, "Open Website…", "globe", "WEB", "OPEN URL", .host("open_url", arg: ""),
          sub: "Type the address in the editor", kw: ["url", "link", "browser"]),
        p("web.youtube", c, "YouTube", "play.rectangle.fill", "YT", "YOUTUBE", .host("open_url", arg: "https://www.youtube.com"), kw: ["video"]),
        p("web.gmail", c, "Gmail", "envelope.fill", "GMAIL", "GMAIL", .host("open_url", arg: "https://mail.google.com"), kw: ["mail", "email"]),
        p("web.meet", c, "New Google Meet", "video.fill", "MEET", "NEW MEET", .host("open_url", arg: "https://meet.new"),
          kw: ["meeting", "call", "video"]),
        p("web.calendar", c, "Google Calendar", "calendar", "CAL", "CALENDAR", .host("open_url", arg: "https://calendar.google.com"),
          kw: ["schedule", "events"]),
        p("web.claude", c, "Claude (new chat)", "sparkles", "CLAUDE", "CLAUDE", .host("open_url", arg: "https://claude.ai/new"),
          kw: ["ai", "chat", "assistant"]),
        p("web.chatgpt", c, "ChatGPT", "bubble.left.and.bubble.right.fill", "GPT", "CHATGPT", .host("open_url", arg: "https://chatgpt.com"),
          kw: ["ai", "chat", "openai"]),
        p("web.github", c, "GitHub", "chevron.left.forwardslash.chevron.right", "GITHUB", "GITHUB", .host("open_url", arg: "https://github.com"),
          kw: ["code", "git"]),
        p("web.google", c, "Google Search", "magnifyingglass.circle", "GOOGLE", "GOOGLE", .host("open_url", arg: "https://www.google.com"),
          kw: ["search"]),
        p("web.newdoc", c, "New Google Doc", "doc.text", "NEWDOC", "NEW DOC", .host("open_url", arg: "https://docs.new"), kw: ["document", "write"]),
        p("web.newsheet", c, "New Google Sheet", "tablecells", "NEWSHT", "NEW SHEET", .host("open_url", arg: "https://sheets.new"),
          kw: ["spreadsheet"]),
    ] }()

    private static let editing: [KeyPreset] = { let c = "Editing"; return [
        p("edit.undo", c, "Undo", "arrow.uturn.backward", "UNDO", "UNDO", K("CMD", "Z"), hold: history, kw: ["history", "revert"]),
        p("edit.redo", c, "Redo", "arrow.uturn.forward", "REDO", "REDO", K("CMD", "SHIFT", "Z"), hold: history, kw: ["history"]),
        p("edit.copy", c, "Copy", "doc.on.doc", "COPY", "COPY", K("CMD", "C"), kw: ["clipboard"]),
        p("edit.cut", c, "Cut", "scissors", "CUT", "CUT", K("CMD", "X"), kw: ["clipboard"]),
        p("edit.paste", c, "Paste", "doc.on.clipboard", "PASTE", "PASTE", K("CMD", "V"), kw: ["clipboard"]),
        p("edit.pasteplain", c, "Paste as Plain Text", "doc.plaintext", "PLAIN", "PASTE PLN", K("OPT", "SHIFT", "CMD", "V"),
          kw: ["clipboard", "match style"]),
        p("edit.selectall", c, "Select All", "checkmark.rectangle", "ALL", "SELECT ALL", K("CMD", "A")),
        p("edit.save", c, "Save", "square.and.arrow.down", "SAVE", "SAVE", K("CMD", "S")),
        p("edit.find", c, "Find", "magnifyingglass", "FIND", "FIND", K("CMD", "F"),
          hold: scrub("MATCHES", K("CMD", "SHIFT", "G"), K("CMD", "G")), kw: ["search"]),
        p("edit.newtab", c, "New Tab", "plus.square.on.square", "NEWTAB", "NEW TAB", K("CMD", "T"), hold: tabsHold, kw: ["browser"]),
        p("edit.newwindow", c, "New Window", "macwindow.badge.plus", "NEW", "NEW", K("CMD", "N"), kw: ["document"]),
        p("edit.closetab", c, "Close Tab / Window", "xmark.square", "CLOSE", "CLOSE TAB", K("CMD", "W"), kw: ["browser"]),
        p("edit.reopen", c, "Reopen Closed Tab", "arrow.counterclockwise", "REOPEN", "REOPEN TAB", K("CMD", "SHIFT", "T"), kw: ["browser", "undo close"]),
        p("edit.zoom", c, "Zoom (hold + turn)", "plus.magnifyingglass", "ZOOM", "ZOOM 100%", K("CMD", "ZERO"), hold: zoomHold,
          sub: "Tap: actual size (⌘0) · hold + turn: zoom out / in", kw: ["bigger", "smaller", "scale"]),
        p("edit.zoomin", c, "Zoom In", "plus.magnifyingglass", "ZOOM+", "ZOOM IN", K("CMD", "EQUALS"), kw: ["bigger"]),
        p("edit.zoomout", c, "Zoom Out", "minus.magnifyingglass", "ZOOM-", "ZOOM OUT", K("CMD", "MINUS"), kw: ["smaller"]),
        p("edit.back", c, "Back", "chevron.backward", "BACK", "BACK", K("CMD", "LEFT_BRACKET"), kw: ["browser", "history"]),
        p("edit.forward", c, "Forward", "chevron.forward", "FWD", "FORWARD", K("CMD", "RIGHT_BRACKET"), kw: ["browser", "history"]),
        p("edit.reload", c, "Reload", "arrow.clockwise", "RELOAD", "RELOAD", K("CMD", "R"), kw: ["browser", "refresh"]),
        p("edit.address", c, "Address Bar", "link", "URL", "ADDRESS", K("CMD", "L"), kw: ["browser", "location"]),
        p("edit.bold", c, "Bold", "bold", "BOLD", "BOLD", K("CMD", "B"), kw: ["format", "text"]),
        p("edit.italic", c, "Italic", "italic", "ITALIC", "ITALIC", K("CMD", "I"), kw: ["format", "text"]),
        p("edit.delete", c, "Delete", "delete.left", "DEL", "DELETE", K("BACKSPACE"), kw: ["backspace", "remove"]),
        p("edit.enter", c, "Return", "return", "ENTER", "ENTER", K("ENTER"), kw: ["confirm", "ok"]),
        p("edit.escape", c, "Escape", "escape", "ESC", "ESCAPE", K("ESCAPE"), kw: ["cancel"]),
    ] }()

    private static let meetings: [KeyPreset] = { let c = "Meetings"; return [
        p("meet.mic", c, "Mic On / Off", "mic.fill", "MIC", "MIC", .host("mic_toggle", arg: nil), bind: "mic",
          sub: "Mutes the call (or the Mac's mic); label shows MIC ON / MUTED", kw: ["mute", "microphone", "zoom", "meet"]),
        p("meet.mute", c, "Mute Mic", "mic.slash.fill", "MICOFF", "MIC OFF", .host("mic_mute", arg: nil), kw: ["microphone"]),
        p("meet.unmute", c, "Unmute Mic", "mic.fill", "MIC ON", "MIC ON", .host("mic_unmute", arg: nil), kw: ["microphone"]),
        p("meet.cam", c, "Camera On / Off", "video.fill", "CAM", "CAMERA", .host("meeting_cam", arg: nil), bind: "cam",
          sub: "Browser call via the extension; label shows CAM ON / OFF", kw: ["video", "webcam"]),
        p("meet.hand", c, "Raise / Lower Hand", "hand.raised.fill", "HAND", "HAND", .host("meeting_hand", arg: nil), kw: ["question"]),
        p("meet.leave", c, "Leave Call (press twice)", "phone.down.fill", "LEAVE", "LEAVE", .host("meeting_leave", arg: nil), confirm: true,
          sub: "Press twice within 1 s so it can't happen by accident", kw: ["hang up", "end"]),
        p("meet.shot", c, "Screenshot Meeting Window", "camera.fill", "SHOT", "SCREENSHOT", .host("meeting_screenshot", arg: nil),
          sub: "Saves just the meeting window to the Desktop", kw: ["slides", "capture"]),
        p("meet.chatmeet", c, "Google Meet: Chat", "bubble.left.fill", "CHAT", "CHAT", K("CTRL", "CMD", "C"), kw: ["messages"]),
        p("meet.chatzoom", c, "Zoom: Chat", "bubble.left.fill", "CHAT", "CHAT", K("OPT", "H"), kw: ["messages"]),
        p("meet.zoomshare", c, "Zoom: Share Screen", "rectangle.on.rectangle.angled", "SHARE", "SHARE", K("CMD", "SHIFT", "S"),
          kw: ["present"]),
    ] }()

    private static let video: [KeyPreset] = { let c = "Video"; return [
        p("vid.resolve.trimhead", c, "Resolve: Ripple Trim Start", "arrow.left.to.line", "<TRIM", "RIPPLE HD", K("CMD", "SHIFT", "LEFT_BRACKET"),
          hold: scrub("EDITS", K("UP_ARROW"), K("DOWN_ARROW")), kw: ["davinci", "resolve", "trim", "head"]),
        p("vid.resolve.blade", c, "Resolve: Blade", "scissors", "CUT", "BLADE", K("CMD", "B"),
          hold: scrub("NUDGE", K("COMMA"), K("PERIOD")), kw: ["davinci", "resolve", "split", "razor"]),
        p("vid.resolve.trimtail", c, "Resolve: Ripple Trim End", "arrow.right.to.line", "TRIM>", "RIPPLE TL", K("CMD", "SHIFT", "RIGHT_BRACKET"),
          hold: scrub("MARKERS", K("SHIFT", "UP_ARROW"), K("SHIFT", "DOWN_ARROW")), kw: ["davinci", "resolve", "trim", "tail"]),
        p("vid.resolve.marker", c, "Resolve: Add Marker", "bookmark.fill", "MARK", "MARKER", K("M"), hold: zoomHold,
          kw: ["davinci", "resolve"]),
        p("vid.resolve.rdel", c, "Resolve: Ripple Delete", "delete.left.fill", "R.DEL", "RIPPLE DEL", K("DELETE"),
          hold: scrub("SHUTTLE", .shuttle(-1), .shuttle(1)), kw: ["davinci", "resolve", "remove", "jkl"]),
        p("vid.resolve.in", c, "Resolve: Mark In", "chevron.left.to.line", "IN", "MARK IN", K("I"),
          hold: scrub("EDITS", K("UP_ARROW"), K("DOWN_ARROW")), kw: ["davinci", "resolve", "in point"]),
        p("vid.resolve.out", c, "Resolve: Mark Out", "chevron.right.to.line", "OUT", "MARK OUT", K("O"),
          hold: scrub("MARKERS", K("SHIFT", "UP_ARROW"), K("SHIFT", "DOWN_ARROW")), kw: ["davinci", "resolve", "out point"]),
        p("vid.resolve.clrio", c, "Resolve: Clear In/Out", "xmark.circle", "CLR IO", "CLEAR I/O", K("OPT", "X"), kw: ["davinci", "resolve"]),
        p("vid.resolve.select", c, "Resolve: Select Clip", "cursorarrow.click", "SELECT", "SEL CLIP", K("SHIFT", "V"),
          hold: scrub("NUDGE", K("COMMA"), K("PERIOD")), kw: ["davinci", "resolve"]),
        p("vid.resolve.lift", c, "Resolve: Lift", "arrow.up.square", "LIFT", "LIFT", K("BACKSPACE"), hold: zoomHold, kw: ["davinci", "resolve", "delete gap"]),
        p("vid.resolve.cutpage", c, "Resolve: Cut Page", "scissors.circle", "CUTPG", "CUT PAGE", K("SHIFT", "THREE"), kw: ["davinci", "resolve", "page"]),
        p("vid.resolve.editpage", c, "Resolve: Edit Page", "film", "EDIT", "EDIT PAGE", K("SHIFT", "FOUR"), kw: ["davinci", "resolve", "page"]),
        p("vid.resolve.colorpage", c, "Resolve: Color Page", "paintpalette.fill", "COLOR", "COLOR PAGE", K("SHIFT", "SIX"),
          kw: ["davinci", "resolve", "page", "grade"]),
        p("vid.resolve.deliver", c, "Resolve: Deliver Page", "square.and.arrow.up", "DELIVR", "DELIVER", K("SHIFT", "EIGHT"),
          kw: ["davinci", "resolve", "page", "export", "render"]),
        p("vid.resolve.node", c, "Resolve: Add Serial Node", "point.3.connected.trianglepath.dotted", "+NODE", "SERIAL ND", K("OPT", "S"),
          hold: scrub("FRAMES", K("LEFT_ARROW"), K("RIGHT_ARROW")), kw: ["davinci", "resolve", "color", "grade"]),
        p("vid.resolve.bypass", c, "Resolve: Bypass Grades", "eye.slash", "BYPASS", "BYPASS ALL", K("SHIFT", "D"), kw: ["davinci", "resolve", "color"]),
        p("vid.resolve.still", c, "Resolve: Grab Still", "photo", "STILL", "GRAB STILL", K("OPT", "CMD", "G"), kw: ["davinci", "resolve", "color"]),
        p("vid.resolve.prev", c, "Resolve: Copy Previous Grade", "doc.on.doc", "=PREV", "COPY PREV", K("EQUALS"), hold: history,
          kw: ["davinci", "resolve", "color"]),
        p("vid.play", c, "Play / Stop (Space)", "playpause.fill", "PLAY", "PLAY", K("SPACE"), kw: ["preview", "playback"]),
        p("vid.imovie.split", c, "iMovie: Split Clip", "scissors", "SPLIT", "SPLIT", K("CMD", "B"),
          hold: scrub("CLIPS", K("UP_ARROW"), K("DOWN_ARROW")), kw: ["imovie", "cut", "blade"]),
        p("vid.imovie.trim", c, "iMovie: Trim to Playhead", "crop", "TRIM>", "TRIM TO PH", K("OPT", "FORWARD_SLASH"), hold: zoomHold,
          kw: ["imovie"]),
        p("vid.imovie.detach", c, "iMovie: Detach Audio", "waveform", "DETACH", "DETACH AUD", K("OPT", "CMD", "B"), kw: ["imovie", "sound"]),
        p("vid.imovie.delete", c, "iMovie: Delete Clip", "delete.left", "DEL", "DELETE", K("BACKSPACE"), kw: ["imovie"]),
    ] }()

    private static let photo: [KeyPreset] = { let c = "Photo"; return [
        p("photo.dt.reject", c, "darktable: Reject", "xmark.circle.fill", "REJECT", "REJECT", K("R"), kw: ["darktable", "cull"]),
        p("photo.dt.star1", c, "darktable: 1 Star", "star.fill", "*1", "1 STAR", K("ONE"), kw: ["darktable", "rate", "cull"]),
        p("photo.dt.star2", c, "darktable: 2 Stars", "star.fill", "*2", "2 STARS", K("TWO"), kw: ["darktable", "rate", "cull"]),
        p("photo.dt.star3", c, "darktable: 3 Stars", "star.fill", "*3", "3 STARS", K("THREE"), kw: ["darktable", "rate", "cull"]),
        p("photo.dt.star4", c, "darktable: 4 Stars", "star.fill", "*4", "4 STARS", K("FOUR"), kw: ["darktable", "rate", "cull"]),
        p("photo.dt.star5", c, "darktable: 5 Stars", "star.fill", "*5", "5 STARS", K("FIVE"),
          hold: scrub("LABEL", K("F1"), K("F3")), kw: ["darktable", "rate", "cull"]),
        p("photo.dt.star0", c, "darktable: Clear Stars", "star.slash", "*0", "NO STARS", K("ZERO"), kw: ["darktable", "rate"]),
        p("photo.dt.copy", c, "darktable: Copy Edits", "doc.on.doc", "COPY", "COPY EDIT", K("CMD", "C"), kw: ["darktable", "history stack"]),
        p("photo.dt.paste", c, "darktable: Paste Edits", "doc.on.clipboard", "PASTE", "PASTE EDIT", K("CMD", "V"), kw: ["darktable"]),
        p("photo.dt.selpaste", c, "darktable: Selective Paste", "doc.on.clipboard.fill", "S.PSTE", "SEL PASTE", K("CMD", "SHIFT", "V"),
          kw: ["darktable"]),
        p("photo.dt.exposure", c, "darktable: Exposure", "plusminus.circle", "EXPOSE", "EXPOSURE", K("E"), kw: ["darktable"]),
        p("photo.dt.undo", c, "darktable: Undo", "arrow.uturn.backward", "UNDO", "UNDO", K("CMD", "Z"),
          hold: scrub("HISTORY", K("CMD", "Z"), K("CMD", "Y")), kw: ["darktable"]),
        p("photo.lr.pick", c, "Lightroom: Pick", "flag.fill", "PICK", "PICK", K("P"), kw: ["lightroom", "flag", "cull"]),
        p("photo.lr.reject", c, "Lightroom: Reject", "flag.slash.fill", "REJECT", "REJECT", K("X"), kw: ["lightroom", "flag", "cull"]),
        p("photo.figma.frame", c, "Figma: Frame", "number", "FRAME", "FRAME", K("F"), kw: ["figma", "design"]),
        p("photo.figma.text", c, "Figma: Text", "textformat", "TEXT", "TEXT", K("T"), kw: ["figma", "design"]),
        p("photo.figma.group", c, "Figma: Group", "square.on.square", "GROUP", "GROUP", K("CMD", "G"), kw: ["figma", "design"]),
        p("photo.figma.component", c, "Figma: Create Component", "puzzlepiece.fill", "COMPNT", "COMPONENT", K("OPT", "CMD", "K"),
          kw: ["figma", "design"]),
        p("photo.figma.fit", c, "Figma: Zoom to Selection", "arrow.up.left.and.down.right.magnifyingglass", "FIT", "ZOOM SEL",
          K("SHIFT", "TWO"), kw: ["figma", "design"]),
    ] }()

    private static let code: [KeyPreset] = { let c = "Code & AI"; return [
        p("code.palette", c, "Command Palette", "command.square", "PALETE", "PALETTE", K("CMD", "SHIFT", "P"), kw: ["vscode", "zed", "cursor"]),
        p("code.gotofile", c, "Go to File", "doc.text.magnifyingglass", "FILES", "GO TO FILE", K("CMD", "P"), kw: ["vscode", "zed", "quick open"]),
        p("code.terminal", c, "Toggle Terminal", "terminal", "TERM", "TERMINAL", K("CTRL", "GRAVE_ACCENT"), kw: ["vscode", "zed", "shell"]),
        p("code.comment", c, "Toggle Comment", "text.bubble", "CMNT", "COMMENT", K("CMD", "FORWARD_SLASH"), kw: ["vscode", "zed", "xcode"]),
        p("code.search", c, "Search in Project", "magnifyingglass", "SEARCH", "SEARCH", K("CMD", "SHIFT", "F"), kw: ["vscode", "zed", "grep"]),
        p("code.definition", c, "Go to Definition", "arrow.turn.down.right", "DEF", "DEFINITION", K("F12"),
          hold: scrub("NAV", K("CTRL", "MINUS"), K("CTRL", "SHIFT", "MINUS")), kw: ["vscode", "navigate"]),
        p("code.xcode.build", c, "Xcode: Build", "hammer.fill", "BUILD", "BUILD", K("CMD", "B"), kw: ["xcode", "compile"]),
        p("code.xcode.run", c, "Xcode: Run", "play.fill", "RUN", "RUN", K("CMD", "R"), kw: ["xcode"]),
        p("code.xcode.stop", c, "Xcode: Stop", "stop.fill", "STOP", "STOP", K("CMD", "PERIOD"), kw: ["xcode"]),
        p("code.xcode.test", c, "Xcode: Test", "checkmark.diamond.fill", "TEST", "TEST", K("CMD", "U"), kw: ["xcode"]),
        p("ai.yes", c, "Agent: Yes", "checkmark.circle.fill", "YES", "YES", K("ONE"), kw: ["claude code", "agent", "approve", "1"]),
        p("ai.always", c, "Agent: Yes, Always", "checkmark.seal.fill", "ALWAYS", "ALWAYS", K("TWO"), kw: ["claude code", "agent", "approve", "2"]),
        p("ai.no", c, "Agent: No", "xmark.circle.fill", "NO", "NO", K("THREE"), kw: ["claude code", "agent", "deny", "3"]),
        p("ai.stop", c, "Agent: Interrupt", "stop.circle.fill", "STOP", "INTERRUPT", K("ESCAPE"), kw: ["claude code", "agent", "escape"]),
        p("ai.mode", c, "Agent: Switch Mode", "arrow.triangle.2.circlepath", "MODE", "MODE", K("SHIFT", "TAB"),
          kw: ["claude code", "agent", "plan", "auto accept"]),
        p("ai.continue", c, "Agent: Continue", "arrow.right.circle.fill", "CONT", "CONTINUE",
          .multi([.text("continue"), K("ENTER")], delayMs: 40), sub: "Types “continue” then Return", kw: ["claude code", "agent"]),
        p("ai.clear", c, "Agent: /clear", "trash", "CLEAR", "CLEAR", .multi([.text("/clear"), K("ENTER")], delayMs: 40),
          sub: "Types “/clear” then Return", kw: ["claude code", "agent", "reset"]),
        p("ai.rewind", c, "Agent: Rewind (Esc Esc)", "arrow.uturn.backward.circle", "REWIND", "REWIND",
          .multi([K("ESCAPE"), K("ESCAPE")], delayMs: 80), kw: ["claude code", "agent", "undo"]),
    ] }()

    private static let text: [KeyPreset] = { let c = "Text & Macros"; return [
        p("text.type", c, "Type Text…", "character.cursor.ibeam", "TEXT", "TYPE TEXT", .text(""),
          sub: "Types what you write in the editor", kw: ["snippet", "string", "type"]),
        p("text.thanks", c, "Snippet: “Thanks!”", "text.quote", "THANKS", "THANKS!", .text("Thanks!"), kw: ["snippet", "reply"]),
        p("text.signoff", c, "Snippet: sign-off", "signature", "SIGN", "SIGN-OFF", .text("Best regards,\n"),
          sub: "Types “Best regards,” and a new line", kw: ["snippet", "email"]),
        p("text.pastego", c, "Macro: Paste + Return", "list.number", "PST+GO", "PASTE+GO", .multi([K("CMD", "V"), K("ENTER")], delayMs: 60),
          kw: ["multi", "steps", "send"]),
        p("text.dupline", c, "Macro: Copy Line Below", "list.number", "DUPLN", "DUP LINE",
          .multi([K("CMD", "LEFT_ARROW"), K("SHIFT", "CMD", "RIGHT_ARROW"), K("CMD", "C"), K("CMD", "RIGHT_ARROW"), K("ENTER"), K("CMD", "V")], delayMs: 40),
          sub: "Several steps: select the line, copy, new line, paste", kw: ["multi", "steps", "duplicate"]),
        p("text.shortcut", c, "Run Shortcut…", "bolt.horizontal.fill", "SHCUT", "SHORTCUT", .host("shortcut", arg: ""),
          sub: "Runs a Shortcuts.app shortcut", kw: ["automation", "shortcuts"]),
        p("text.shell", c, "Run Shell Command…", "terminal.fill", "SHELL", "SHELL", .host("shell", arg: ""),
          sub: "Runs a command with zsh", kw: ["script", "terminal", "command"]),
        p("text.applescript", c, "Run AppleScript…", "applescript", "SCRIPT", "SCRIPT", .host("applescript", arg: ""),
          sub: "Runs AppleScript source", kw: ["automation", "osascript"]),
    ] }()

    private static let pad: [KeyPreset] = { let c = "Pad"; return [
        p("pad.next", c, "Next Profile", "chevron.right.square", "PROF>", "NEXT PROF", .profile("next"), kw: ["switch", "page"]),
        p("pad.prev", c, "Previous Profile", "chevron.left.square", "<PROF", "PREV PROF", .profile("prev"), kw: ["switch", "page"]),
        p("pad.shuttle", c, "Shuttle (hold + turn)", "forward.fill", "SHUTL", "SHUTTLE", .shuttle(0),
          hold: scrub("SHUTTLE", .shuttle(-1), .shuttle(1)), sub: "Tap: stop (K) · hold + turn: J / L faster", kw: ["jkl", "video", "scrub"]),
        p("pad.shuttlefwd", c, "Shuttle Forward (L)", "forward.fill", "FWD", "SHUTTLE >", .shuttle(1), kw: ["jkl", "video"]),
        p("pad.shuttlerev", c, "Shuttle Reverse (J)", "backward.fill", "REV", "SHUTTLE <", .shuttle(-1), kw: ["jkl", "video"]),
        p("pad.shuttlestop", c, "Shuttle Stop (K)", "stop.fill", "STOP", "STOP", .shuttle(0), kw: ["jkl", "video"]),
        p("pad.empty", c, "Empty Key", "circle.dashed", "", "", .none, sub: "Does nothing", kw: ["blank", "clear", "none"]),
    ] }()

    // MARK: - Knob presets

    private static func knob(_ id: String, _ title: String, _ sym: String, _ label: String, _ l: Action, _ r: Action,
                             fast: (Action, Action)? = nil, press: Action = .none, sub: String) -> KnobPreset {
        KnobPreset(id: id, title: title, symbol: sym,
                   knob: Knob(label: label, turn: Turn(left: l, right: r, fastLeft: fast?.0, fastRight: fast?.1), press: press),
                   subtitle: sub)
    }

    static let knobs: [KnobPreset] = [
        knob("knob.volume", "Volume", "speaker.wave.2.fill", "VOLUME", .media("VOLUME_DECREMENT"), .media("VOLUME_INCREMENT"),
             press: .media("MUTE"), sub: "Turn: volume · press: mute"),
        knob("knob.volumeplay", "Volume + Play", "speaker.wave.2.circle.fill", "VOLUME", .media("VOLUME_DECREMENT"), .media("VOLUME_INCREMENT"),
             press: .media("PLAY_PAUSE"), sub: "Turn: volume · press: play / pause"),
        knob("knob.scroll", "Scroll", "scroll", "SCROLL", K("UP_ARROW"), K("DOWN_ARROW"), fast: (K("PAGE_UP"), K("PAGE_DOWN")),
             press: K("CMD", "L"), sub: "↑ / ↓ · spin fast: page up / down · press: ⌘L"),
        knob("knob.jog", "Jog Frames", "film", "JOG", K("LEFT_ARROW"), K("RIGHT_ARROW"), fast: (K("SHIFT", "LEFT_ARROW"), K("SHIFT", "RIGHT_ARROW")),
             press: K("SPACE"), sub: "← / → a frame · spin fast: a second · press: play"),
        knob("knob.zoom", "Timeline Zoom", "plus.magnifyingglass", "ZOOM", K("CMD", "MINUS"), K("CMD", "EQUALS"),
             press: K("SHIFT", "Z"), sub: "⌘- / ⌘= · press: zoom to fit (⇧Z)"),
        knob("knob.tabs", "Browser Tabs", "square.on.square", "TABS", K("CTRL", "SHIFT", "TAB"), K("CTRL", "TAB"),
             press: K("CMD", "T"), sub: "⌃⇧⇥ / ⌃⇥ · press: new tab"),
        knob("knob.editortabs", "Editor Tabs", "doc.on.doc", "TABS", K("CMD", "SHIFT", "LEFT_BRACKET"), K("CMD", "SHIFT", "RIGHT_BRACKET"),
             press: K("CMD", "S"), sub: "⇧⌘[ / ⇧⌘] · press: save"),
        knob("knob.undo", "Undo History", "arrow.uturn.backward", "UNDO", K("CMD", "Z"), K("CMD", "SHIFT", "Z"),
             press: K("CMD", "S"), sub: "Turn back: undo · forward: redo · press: save"),
        knob("knob.brightness", "Brightness", "sun.max.fill", "BRIGHT", .media("BRIGHTNESS_DECREMENT"), .media("BRIGHTNESS_INCREMENT"),
             sub: "Screen brightness"),
        knob("knob.spaces", "Spaces", "rectangle.on.rectangle", "SPACES", K("CTRL", "LEFT_ARROW"), K("CTRL", "RIGHT_ARROW"),
             press: K("CTRL", "UP_ARROW"), sub: "⌃← / ⌃→ · press: Mission Control"),
        knob("knob.clips", "Clips / List", "list.bullet", "CLIPS", K("UP_ARROW"), K("DOWN_ARROW"),
             press: K("SPACE"), sub: "↑ / ↓ · press: play"),
        knob("knob.tracks", "Tracks", "music.note.list", "TRACKS", .media("SCAN_PREVIOUS_TRACK"), .media("SCAN_NEXT_TRACK"),
             press: .media("PLAY_PAUSE"), sub: "Previous / next track · press: play / pause"),
        knob("knob.pick", "Pick from List", "hand.point.up.left.fill", "PICK", K("UP_ARROW"), K("DOWN_ARROW"),
             fast: (K("PAGE_UP"), K("PAGE_DOWN")), press: K("ENTER"), sub: "↑ / ↓ · press: Return (menus, agents)"),
        knob("knob.photos", "Photos", "photo.on.rectangle", "PHOTOS", K("LEFT_ARROW"), K("RIGHT_ARROW"),
             press: K("F"), sub: "← / → · press: F (full preview)"),
        knob("knob.none", "None", "circle.slash", "", .none, .none, sub: "The knob does nothing"),
    ]

    // MARK: - Templates

    private static func pk(_ id: String) -> Key { staticByID[id]?.key ?? Key() }

    private static func template(_ id: String, _ title: String, _ sym: String, _ summary: String, knob kid: String,
                                 _ keyIDs: [String]) -> ProfileTemplate {
        ProfileTemplate(id: id, title: title, symbol: sym, summary: summary,
                        knob: knobs.first { $0.id == kid }?.knob ?? Knob(label: "", turn: Turn(), press: .none),
                        keys: keyIDs.map(pk))
    }

    static let templates: [ProfileTemplate] = [
        template("template.generic-app", "Generic App", "app.fill", "Undo, redo, copy, paste, save, find · knob scrolls",
                 knob: "knob.scroll", ["edit.undo", "edit.redo", "edit.copy", "edit.paste", "edit.save", "edit.find"]),
        template("template.media", "Media Control", "music.note", "Play, tracks, mute, brightness · knob is volume",
                 knob: "knob.volume", ["media.prev", "media.playpause", "media.next", "media.mute", "media.brightness", "shot.area"]),
        template("template.video", "Video Editing (Resolve)", "film", "Ripple trims, blade, marker, undo, ripple delete · knob jogs",
                 knob: "knob.jog", ["vid.resolve.trimhead", "vid.resolve.blade", "vid.resolve.trimtail",
                                    "vid.resolve.marker", "edit.undo", "vid.resolve.rdel"]),
        template("template.meeting", "Meeting", "video.fill", "Mic, camera, hand, chat, screenshot, leave · knob is volume",
                 knob: "knob.volume", ["meet.mic", "meet.cam", "meet.hand", "meet.chatmeet", "meet.shot", "meet.leave"]),
        template("template.browser", "Browser", "safari", "Tabs, back / forward, reopen, screenshot · knob scrolls",
                 knob: "knob.scroll", ["edit.newtab", "edit.closetab", "edit.reopen", "edit.back", "edit.forward", "shot.area"]),
        template("template.coding", "Coding", "chevron.left.forwardslash.chevron.right", "Palette, files, terminal, comment, search, definition · knob switches tabs",
                 knob: "knob.editortabs", ["code.palette", "code.gotofile", "code.terminal", "code.comment", "code.search", "code.definition"]),
        template("template.agent", "AI Agent", "sparkles", "Yes, always, interrupt, mode, continue, screenshot · knob picks",
                 knob: "knob.pick", ["ai.yes", "ai.always", "ai.stop", "ai.mode", "ai.continue", "shot.areaclip"]),
        template("template.photo", "Photo Culling", "photo.stack", "Reject, stars, copy / paste edits · knob steps photos",
                 knob: "knob.photos", ["photo.dt.reject", "photo.dt.star1", "photo.dt.star3", "photo.dt.star5", "photo.dt.copy", "photo.dt.paste"]),
        ProfileTemplate(id: "template.blank", title: "Blank", symbol: "square.dashed", summary: "Six empty keys, knob does nothing",
                        knob: Knob(label: "", turn: Turn(), press: .none), keys: Array(repeating: Key(), count: 6)),
    ]
}
