// Visual mock of the pad: 128×64 OLED preview, 3×2 key caps and the knob. Everything is
// sized from one `unit` (the key width) so the editor can scale the pad to its window.
import AppKit
import CutPadSystem
import SwiftUI

/// Geometry of the pad drawing, derived from the key width.
struct PadMetrics {
    var unit: CGFloat = 104
    var keyW: CGFloat { unit }
    var keyH: CGFloat { (unit * 0.82).rounded() }
    var gap: CGFloat { (unit * 0.13).rounded() }
    var inset: CGFloat { (unit * 0.24).rounded() }
    var oledW: CGFloat { keyW * 2 + gap }
    var oledH: CGFloat { (oledW / 2).rounded() }
    var knob: CGFloat { (min(unit * 0.86, oledH - 20)).rounded() }
    var size: CGSize {
        CGSize(width: keyW * 3 + gap * 2 + inset * 2,
               height: inset * 2 + oledH + gap * 1.5 + keyH * 2 + gap)
    }
    /// Largest pad that fits `avail`, with the key width clamped to [minUnit, maxUnit].
    static func fitting(_ avail: CGSize, minUnit: CGFloat = 78, maxUnit: CGFloat = 150) -> PadMetrics {
        let one = PadMetrics(unit: 100).size
        let u = min(avail.width / one.width, avail.height / one.height) * 100
        return PadMetrics(unit: max(minUnit, min(maxUnit, u.rounded(.down))))
    }
}

/// Static composite (used by the self-test renderer and anywhere a plain preview is enough).
struct DeviceMockup: View {
    let profile: Profile
    @Binding var selection: Slot?
    var pressed: Set<Int> = []
    var knobDown = false
    var knobPosition = 0
    var overrides: [Int: AppModel.BindValue] = [:]
    var live = false
    var pinned = false
    var issueSlots: Set<Slot> = []
    var metrics = PadMetrics()

    var body: some View {
        PadBody(color: profile.color, metrics: metrics) {
            OLEDPreview(profile: profile, overrides: overrides, live: live, pinned: pinned)
                .frame(width: metrics.oledW, height: metrics.oledH)
        } knob: {
            KnobCap(label: profile.knob.label, size: metrics.knob, selected: selection == .knob, down: knobDown,
                    position: knobPosition, hasIssue: issueSlots.contains(.knob))
                .onTapGesture { selection = .knob }
        } key: { i in
            KeyCap(index: i, key: i < profile.keys.count ? profile.keys[i] : Key(),
                   metrics: metrics, override: overrides[i], selected: selection == .key(i),
                   pressed: pressed.contains(i), hasIssue: issueSlots.contains(.key(i)))
                .onTapGesture { selection = .key(i) }
        }
    }
}

/// The pad's housing with the OLED + knob row on top and the 3×2 key grid below.
struct PadBody<O: View, K: View, C: View>: View {
    let color: String
    var metrics: PadMetrics
    var flash = false
    @ViewBuilder var oled: () -> O
    @ViewBuilder var knob: () -> K
    @ViewBuilder var key: (Int) -> C

    var body: some View {
        let m = metrics
        VStack(spacing: m.gap * 1.5) {
            HStack(spacing: m.gap) {
                oled()
                knob().frame(width: m.keyW, height: m.oledH)
            }
            Grid(horizontalSpacing: m.gap, verticalSpacing: m.gap) {
                ForEach(0..<2, id: \.self) { row in
                    GridRow {
                        ForEach(0..<3, id: \.self) { col in key(row * 3 + col) }
                    }
                }
            }
        }
        .padding(m.inset)
        .frame(width: m.size.width, height: m.size.height)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: m.unit * 0.24, style: .continuous)
                    .fill(LinearGradient(colors: [Color(white: 0.21), Color(white: 0.11)], startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: m.unit * 0.24, style: .continuous)
                    .strokeBorder(LinearGradient(colors: [.white.opacity(0.16), .white.opacity(0.02)], startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.35), radius: 18, y: 10)
        )
        .overlay(alignment: .topLeading) {
            let c = flash ? Color.white : Color(hex: color)
            Circle().fill(c)
                .frame(width: max(7, m.unit * 0.075), height: max(7, m.unit * 0.075))
                .shadow(color: c, radius: 6)
                .padding(m.inset * 0.42)
                .help("NeoPixel colour")
                .animation(.easeOut(duration: 0.15), value: flash)
        }
        .overlay(alignment: .bottomTrailing) {
            Text("CUTPAD")
                .font(.system(size: max(7, m.unit * 0.065), weight: .heavy, design: .rounded))
                .tracking(2)
                .foregroundStyle(.white.opacity(0.16))
                .padding(.trailing, m.inset)
                .padding(.bottom, m.inset * 0.3)
        }
    }
}

// MARK: - OLED

struct OLEDPreview: View {
    let profile: Profile
    var overrides: [Int: AppModel.BindValue] = [:]
    var live = false
    var pinned = false
    /// Big middle text (a fired key's toast), as the pad shows it for 0.7 s.
    var toast: String? = nil
    var highlightKey: Int? = nil

    var body: some View {
        GeometryReader { g in
            let s = g.size.width / 128          // points per OLED pixel
            VStack(spacing: 0) {
                // Header (inverted), 11 px
                HStack(spacing: 0) {
                    Text(profile.name.prefix(Limits.profileName))
                    Spacer(minLength: 2)
                    Text((live ? "*" : "") + (pinned ? "PIN" : String(profile.knob.label.prefix(Limits.knobLabel))))
                }
                .font(.system(size: 8 * s, weight: .bold, design: .monospaced))
                .padding(.horizontal, 2 * s)
                .frame(height: 11 * s)
                .foregroundStyle(.black)
                .background(Color.white)

                // Middle big text, 31 px
                Text(toast ?? String(profile.knob.label.prefix(Limits.knobLabel)))
                    .font(.system(size: 16 * s, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .frame(maxWidth: .infinity)
                    .frame(height: 31 * s)

                // Key labels: 2 rows × 11 px
                ForEach(0..<2, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(0..<3, id: \.self) { col in
                            let i = row * 3 + col
                            let k = i < profile.keys.count ? profile.keys[i] : Key()
                            let ov = overrides[i]
                            let inv = (ov?.inverted ?? false) != (highlightKey == i)
                            Text(String((ov?.label ?? k.label).prefix(Limits.keyLabel)))
                                .font(.system(size: 7.5 * s, weight: .medium, design: .monospaced))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                                .foregroundStyle(inv ? .black : .white)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .background(inv ? Color.white : Color.clear)
                                .padding(.horizontal, 0.5 * s)
                        }
                    }
                    .frame(height: 11 * s)
                }
            }
            .frame(width: g.size.width, height: g.size.height, alignment: .top)
            .background(Color.black)
        }
        .aspectRatio(2, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .padding(6)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.04)))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.08)))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("OLED preview")
    }
}

// MARK: - What a key does, as a small glyph

enum ActionGlyph: Equatable {
    case symbol(String)
    case app(String)        // bundle id
    case chord(String)      // "⌘⇧4"

    @MainActor static func of(_ a: Action) -> ActionGlyph? {
        // Shortcuts show their chord (the same chord means different things in different apps).
        if case .keys = a {} else if let s = presetSymbol(a) { return .symbol(s) }
        switch a {
        case .none, .unknown: return nil
        case .keys(let k): return k.isEmpty ? nil : .chord(KeyNames.chordString(k))
        case .media(let c):
            switch c {
            case "PLAY_PAUSE": return .symbol("playpause.fill")
            case "SCAN_NEXT_TRACK": return .symbol("forward.end.fill")
            case "SCAN_PREVIOUS_TRACK": return .symbol("backward.end.fill")
            case "STOP": return .symbol("stop.fill")
            case "MUTE": return .symbol("speaker.slash.fill")
            case "VOLUME_INCREMENT": return .symbol("speaker.plus.fill")
            case "VOLUME_DECREMENT": return .symbol("speaker.minus.fill")
            case "BRIGHTNESS_INCREMENT": return .symbol("sun.max.fill")
            case "BRIGHTNESS_DECREMENT": return .symbol("sun.min.fill")
            default: return .symbol("playpause")
            }
        case .text: return .symbol("character.cursor.ibeam")
        case .shuttle(let s): return .symbol(s < 0 ? "backward.fill" : (s > 0 ? "forward.fill" : "stop.fill"))
        case .profile(let to): return .symbol(to == "prev" ? "chevron.left.square" : (to == "next" ? "chevron.right.square" : "square.stack.3d.up"))
        case .multi(let steps, _): return steps.first.flatMap(of) ?? .symbol("list.number")
        case .host(let h, let arg):
            switch h {
            case "open_app": return (arg?.isEmpty == false) ? .app(arg!) : .symbol("app")
            case "open_url": return .symbol("globe")
            case "shell": return .symbol("terminal")
            case "applescript": return .symbol("applescript")
            case "shortcut": return .symbol("square.2.layers.3d")
            case "mic_toggle", "mic_unmute": return .symbol("mic.fill")
            case "mic_mute": return .symbol("mic.slash.fill")
            case "meeting_cam": return .symbol("video.fill")
            case "meeting_hand": return .symbol("hand.raised.fill")
            case "meeting_leave": return .symbol("phone.down.fill")
            default: return .symbol("macwindow")
            }
        }
    }

    /// The library's symbol for a preset with exactly this action, if any.
    @MainActor private static var memo: (count: Int, map: [Action: String]) = (-1, [:])
    @MainActor private static func presetSymbol(_ a: Action) -> String? {
        let presets = PresetCatalog.shared.keyPresets
        if memo.count != presets.count {
            var m: [Action: String] = [:]
            for p in presets where m[p.key.tap] == nil { m[p.key.tap] = p.symbol }
            memo = (presets.count, m)
        }
        if case .host("open_app", _) = a { return nil }   // prefer the real app icon
        return memo.map[a]
    }
}

struct ActionGlyphView: View {
    let glyph: ActionGlyph
    var size: CGFloat = 18
    var body: some View {
        switch glyph {
        case .symbol(let s):
            Image(systemName: s).font(.system(size: size, weight: .medium)).symbolRenderingMode(.hierarchical)
        case .app(let id):
            Image(nsImage: AppInfo.icon(for: id, points: 32)).resizable().interpolation(.high)
                .frame(width: size * 1.35, height: size * 1.35)
        case .chord(let c):
            Text(c).font(.system(size: size * 0.82, weight: .semibold, design: .rounded))
                .lineLimit(1).minimumScaleFactor(0.5)
        }
    }
}

// MARK: - Key cap

struct KeyCap: View {
    let index: Int
    let key: Key
    var metrics = PadMetrics()
    var override: AppModel.BindValue?
    var selected = false
    var pressed = false
    var hasIssue = false
    var dropTarget = false
    var flash = false

    var body: some View {
        let u = metrics.unit
        let label = override?.label ?? key.label
        let empty = label.isEmpty && key.tap.isNone && key.hold == nil && key.double == nil
        VStack(spacing: u * 0.04) {
            Group {
                if let g = ActionGlyph.of(key.tap) {
                    ActionGlyphView(glyph: g, size: u * 0.2)
                } else if empty {
                    Image(systemName: "plus").font(.system(size: u * 0.16, weight: .light))
                        .foregroundStyle(.white.opacity(0.3))
                } else {
                    Color.clear
                }
            }
            .frame(height: u * 0.3)
            .foregroundStyle(.white.opacity(0.88))
            // The label exactly as the OLED shows it (≤6 chars, monospaced, white on black).
            Text(empty ? " " : (label.isEmpty ? "—" : String(label.prefix(Limits.keyLabel))))
                .font(.system(size: u * 0.13, weight: .bold, design: .monospaced))
                .foregroundStyle(override?.inverted == true ? .black : .white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(.horizontal, u * 0.05)
                .frame(width: u * 0.76, height: u * 0.2)
                .background(RoundedRectangle(cornerRadius: 3).fill(override?.inverted == true ? Color.white : Color.black.opacity(empty ? 0 : 0.85)))
        }
        .frame(width: metrics.keyW, height: metrics.keyH)
        .background(cap)
        .overlay(ring)
        .overlay(alignment: .topLeading) {
            Text("B\(index + 1)").font(.system(size: max(7, u * 0.075), weight: .bold)).foregroundStyle(.white.opacity(0.32))
                .padding(u * 0.06)
        }
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 2) {
                if key.hold != nil { Image(systemName: "dial.low").help("Hold + turn: \(key.hold!.name)") }
                if key.confirm { Image(systemName: "hand.tap").help("Double-tap to confirm") }
                if let d = key.double {
                    Text("x2").fontWeight(.heavy).help("Double-click: \(actionSummary(d))")
                }
                if let b = key.bind { Image(systemName: bindSymbol(b)).help("Live label: \(b)") }
            }
            .font(.system(size: max(7, u * 0.075)))
            .foregroundStyle(.white.opacity(0.5))
            .padding(u * 0.06)
        }
        .scaleEffect(pressed ? 0.95 : 1)
        .animation(.easeOut(duration: 0.08), value: pressed)
        .animation(.easeOut(duration: 0.12), value: dropTarget)
        .contentShape(RoundedRectangle(cornerRadius: u * 0.13, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Key B\(index + 1), \(key.label)")
    }

    private var cap: some View {
        let r = metrics.unit * 0.13
        let hot = pressed || flash
        return RoundedRectangle(cornerRadius: r, style: .continuous)
            .fill(LinearGradient(colors: hot ? [Color(white: 0.46), Color(white: 0.36)]
                                     : (dropTarget ? [Color.accentColor.opacity(0.55), Color.accentColor.opacity(0.3)]
                                                   : [Color(white: 0.31), Color(white: 0.21)]),
                                 startPoint: .top, endPoint: .bottom))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous)
                .strokeBorder(LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .top, endPoint: .center), lineWidth: 1))
            .shadow(color: flash ? .white.opacity(0.7) : .black.opacity(pressed ? 0.1 : 0.5),
                    radius: flash ? 10 : (pressed ? 1 : 3), y: pressed || flash ? 0 : 3)
    }

    @ViewBuilder private var ring: some View {
        let r = metrics.unit * 0.13
        if dropTarget {
            RoundedRectangle(cornerRadius: r + 3, style: .continuous)
                .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4]))
                .padding(-4)
        } else if selected {
            RoundedRectangle(cornerRadius: r + 4, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: 3)
                .padding(-5)
                .shadow(color: .accentColor.opacity(0.6), radius: 6)
        } else if hasIssue {
            RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(Color.red.opacity(0.85), lineWidth: 2)
        }
    }

    private func bindSymbol(_ b: String) -> String {
        switch b { case "mic": return "mic"; case "cam": return "video"; case "speaker": return "speaker.wave.2"; case "clock": return "clock"; default: return "bolt" }
    }
}

// MARK: - Knob

struct KnobCap: View {
    let label: String
    var size: CGFloat = 92
    var selected = false
    var down = false
    var position = 0
    var hasIssue = false
    var dropTarget = false
    var flash = false

    var body: some View {
        VStack(spacing: size * 0.08) {
            ZStack {
                Circle()
                    .fill(AngularGradient(colors: [Color(white: 0.38), Color(white: 0.17), Color(white: 0.34), Color(white: 0.15), Color(white: 0.38)], center: .center))
                    .shadow(color: flash ? .white.opacity(0.7) : .black.opacity(0.55), radius: flash ? 10 : (down ? 1 : 6), y: down ? 0 : 4)
                Circle().inset(by: size * 0.11)
                    .fill(RadialGradient(colors: [Color(white: down ? 0.36 : 0.28), Color(white: down ? 0.28 : 0.2)],
                                         center: .topLeading, startRadius: 2, endRadius: size))
                if dropTarget { Circle().inset(by: size * 0.11).fill(Color.accentColor.opacity(0.4)) }
                Capsule().fill(Color.white.opacity(0.85))
                    .frame(width: max(3, size * 0.045), height: size * 0.16)
                    .offset(y: -size * 0.3)
                    .rotationEffect(.degrees(Double(position) * 18))
                    .animation(.easeOut(duration: 0.12), value: position)
            }
            .frame(width: size, height: size)
            .scaleEffect(down ? 0.96 : 1)
            .overlay {
                if dropTarget {
                    Circle().strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, dash: [6, 4])).padding(-5)
                } else if selected {
                    Circle().strokeBorder(Color.accentColor, lineWidth: 3).padding(-6)
                        .shadow(color: .accentColor.opacity(0.6), radius: 6)
                } else if hasIssue {
                    Circle().strokeBorder(Color.red, lineWidth: 2).padding(-4)
                }
            }
            Text(label.isEmpty ? "KNOB" : label)
                .font(.system(size: max(9, size * 0.12), weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Knob, \(label)")
    }
}
