// Human-readable output: tables, the pad grid, status. Machines use --json instead.
import Foundation

enum Render {
    static func width(_ s: String) -> Int { s.count }

    static func pad(_ s: String, _ w: Int) -> String {
        let n = width(s)
        return n >= w ? s : s + String(repeating: " ", count: w - n)
    }

    static func clip(_ s: String, _ w: Int) -> String {
        guard width(s) > w, w > 1 else { return s }
        return String(s.prefix(w - 1)) + "…"
    }

    /// A plain aligned table. `maxWidths` clips columns (0 = unlimited).
    static func table(_ header: [String], _ rows: [[String]], maxWidths: [Int] = []) -> String {
        let rows = rows.map { r in r.enumerated().map { i, c in
            let m = i < maxWidths.count ? maxWidths[i] : 0
            return m > 0 ? clip(c, m) : c
        } }
        var w = header.map(width)
        for r in rows { for (i, c) in r.enumerated() where i < w.count { w[i] = max(w[i], width(c)) } }
        func line(_ cells: [String]) -> String {
            cells.enumerated().map { i, c in i == cells.count - 1 ? c : pad(c, w[i]) }
                .joined(separator: "  ").trimmingCharacters(in: .whitespaces)
        }
        return ([line(header)] + rows.map(line)).joined(separator: "\n")
    }

    // MARK: Profile grid

    static func keyMarks(_ k: JSON) -> String {
        var m: [String] = []
        if let h = k["hold"], !h.isNull { m.append("~" + (h["name"]?.string ?? "HOLD")) }
        if k["confirm"]?.bool == true { m.append("x2") }
        if let d = k["double"], !d.isNull { m.append("+x2") }
        if let b = k["bind"]?.string { m.append("@" + b) }
        return m.joined(separator: " ")
    }

    /// The pad as a 3×2 grid plus a line per key and the knob.
    static func profile(_ p: JSON) -> String {
        var out: [String] = []
        let id = p["id"]?.string ?? "?"
        let name = p["name"]?.string ?? "?"
        let apps = p["apps"]?.array?.compactMap { $0.string } ?? []
        out.append("\(name)  (\(id))  color \(p["color"]?.string ?? "–")  apps: \(apps.isEmpty ? "manual only" : apps.joined(separator: ", "))")
        out.append("enabled: \(ProfileFlags.enabled(p) ? "on (on the pad)" : "off (kept on the Mac, not on the pad)")  knob picker: \(ProfileFlags.pickerText(p))")
        if let oe = p["onEnter"], !oe.isNull { out.append("on enter: \(ActionSpec.describe(oe))") }
        let keys = p["keys"]?.array ?? []
        let cw = 12
        let bar = String(repeating: "─", count: cw)
        func cell(_ i: Int, _ line: Int) -> String {
            guard i < keys.count else { return String(repeating: " ", count: cw) }
            let k = keys[i]
            if line == 0 { return pad(" \(i + 1) " + (k["label"]?.string ?? ""), cw) }
            return pad("   " + clip(keyMarks(k), cw - 3), cw)
        }
        let knob = p["knob"] ?? .null
        let side = ["   KNOB  " + (knob["label"]?.string ?? ""), "", "", "", ""]
        out.append("┌" + [bar, bar, bar].joined(separator: "┬") + "┐")
        for row in 0..<2 {
            for line in 0..<2 {
                let s = "│" + (0..<3).map { cell(row * 3 + $0, line) }.joined(separator: "│") + "│"
                let extra = row == 0 && line == 0 ? side[0] : ""
                out.append(s + extra)
            }
            if row == 0 { out.append("├" + [bar, bar, bar].joined(separator: "┼") + "┤") }
        }
        out.append("└" + [bar, bar, bar].joined(separator: "┴") + "┘")
        var rows: [[String]] = []
        for (i, k) in keys.enumerated() {
            var what = ActionSpec.describe(k["tap"])
            if let h = k["hold"], !h.isNull {
                what += "   hold+turn \(h["name"]?.string ?? ""): \(ActionSpec.describe(h["left"])) / \(ActionSpec.describe(h["right"]))"
            }
            if k["confirm"]?.bool == true { what += "   (double tap)" }
            if let d = k["double"], !d.isNull {
                let dt = k["doubleToast"]?.string ?? ""
                what += "   x2: \(ActionSpec.describe(d))" + (dt.isEmpty ? "" : " (toast \(dt))")
            }
            if let b = k["bind"]?.string { what += "   bind \(b)" }
            let toast = k["toast"]?.string ?? ""
            rows.append(["\(i + 1)", k["label"]?.string ?? "", toast, what])
        }
        let t = knob["turn"] ?? .null
        var kw = "turn \(ActionSpec.describe(t["left"])) / \(ActionSpec.describe(t["right"]))"
        if let fl = t["fastLeft"], !fl.isNull { kw += "   fast \(ActionSpec.describe(fl)) / \(ActionSpec.describe(t["fastRight"]))" }
        kw += "   press \(ActionSpec.describe(knob["press"]))"
        if let d = knob["doublePress"], !d.isNull { kw += "   x2: \(ActionSpec.describe(d))" }
        rows.append(["knob", knob["label"]?.string ?? "", "", kw])
        out.append(table(["SLOT", "LABEL", "TOAST", "ACTION"], rows))
        return out.joined(separator: "\n")
    }

    static func key(_ k: JSON, slot: String) -> String {
        if k["turn"] != nil { // knob
            let t = k["turn"] ?? .null
            var s = "knob  \(k["label"]?.string ?? "")\n  turn:  \(ActionSpec.describe(t["left"])) / \(ActionSpec.describe(t["right"]))"
            if let fl = t["fastLeft"], !fl.isNull { s += "\n  fast:  \(ActionSpec.describe(fl)) / \(ActionSpec.describe(t["fastRight"]))" }
            s += "\n  press: \(ActionSpec.describe(k["press"]))"
            if let d = k["doublePress"], !d.isNull { s += "\n  x2:    \(ActionSpec.describe(d))  (double press)" }
            return s
        }
        var s = "key \(slot)  \(k["label"]?.string ?? "")"
        if let t = k["toast"]?.string, !t.isEmpty { s += "  (toast \(t))" }
        s += "\n  tap:  \(ActionSpec.describe(k["tap"]))"
        if let h = k["hold"], !h.isNull {
            s += "\n  hold+turn \(h["name"]?.string ?? ""): \(ActionSpec.describe(h["left"])) / \(ActionSpec.describe(h["right"]))"
        }
        if k["confirm"]?.bool == true { s += "\n  confirm: double tap" }
        if let d = k["double"], !d.isNull {
            let dt = k["doubleToast"]?.string ?? ""
            s += "\n  x2:   \(ActionSpec.describe(d))  (double click\(dt.isEmpty ? "" : ", toast \(dt)"))"
        }
        if let b = k["bind"]?.string { s += "\n  bind: \(b)" }
        return s
    }

    // MARK: Status

    static func status(_ s: JSON) -> String {
        var out: [String] = []
        out.append("CutPad      \(s["app"]?["version"]?.text ?? "?")")
        let pad = s["pad"] ?? .null
        if pad["connected"]?.bool == true {
            var line = "connected"
            if let fw = pad["firmware"], !fw.isNull { line += ", firmware \(fw.text)" }
            if let port = pad["port"]?.string { line += ", \(port)" }
            out.append("Pad         \(line)")
        } else {
            out.append("Pad         not connected")
        }
        if let p = pad["profile"], !p.isNull {
            out.append("Profile     \(p["name"]?.text ?? "?") (\(p["id"]?.text ?? "?"))")
        }
        if let pin = pad["pinned"], !pin.isNull, pin.bool != false {
            out.append("Pinned      \(pin.string ?? "yes") (meeting or manual pin)")
        }
        if let sy = s["sync"], !sy.isNull {
            let d = sy["detail"]?.text ?? ""
            out.append("Sync        \(sy["state"]?.text ?? "?")\(d.isEmpty ? "" : " – \(d)")")
        }
        if let m = s["meeting"], !m.isNull {
            out.append("Meeting     \(m["active"]?.bool == true ? "active, profile \(m["profile"]?.text ?? "?")" : "none")")
        }
        if let b = s["bridge"], !b.isNull {
            let clients = b["clients"]?.array?.map { $0.text } ?? []
            var line = clients.isEmpty ? "no browser extension connected" : "extension in \(clients.joined(separator: ", "))"
            if let c = b["call"], !c.isNull {
                line += "; call on \(c["site"]?.text ?? "?") mic \(c["mic"]?.text ?? "?") cam \(c["cam"]?.text ?? "?")"
            }
            out.append("Bridge      \(line)")
        }
        return out.joined(separator: "\n")
    }

    static func profilesTable(_ list: JSON) -> String {
        let rows = (list.array ?? []).enumerated().map { i, p -> [String] in
            let apps = p["apps"]?.array?.compactMap { $0.string } ?? []
            let on = ProfileFlags.enabled(p)
            return [String(i), p["id"]?.string ?? "", p["name"]?.string ?? "", on ? "on" : "off",
                    ProfileFlags.pickerText(p), !on ? "–" : p["onPad"]?.bool == false ? "no" : "yes",
                    apps.isEmpty ? "–" : apps.joined(separator: ", ")]
        }
        return table(["#", "ID", "NAME", "ENABLED", "PICKER", "SYNCED", "APPS"], rows, maxWidths: [0, 0, 0, 0, 0, 0, 60])
    }

    /// One validation problem: a string, or {message, severity, profile, slot} (§9 details).
    static func problem(_ p: JSON) -> String {
        if let s = p.string { return s }
        guard let m = p["message"]?.string else { return p.serialized() }
        var whereParts: [String] = []
        if let pid = p["profile"]?.string { whereParts.append(pid) }
        if let n = p["slot"]?.int { whereParts.append("key \(n)") } else if p["slot"]?.string == "knob" { whereParts.append("knob") }
        if let path = p["path"]?.string { whereParts.append(path) }
        return whereParts.isEmpty ? m : whereParts.joined(separator: " ") + ": " + m
    }

    static func problems(_ v: JSON) -> String {
        func lines(_ j: JSON?) -> [String] { (j?.array ?? []).map(problem) }
        let e = lines(v["errors"]), w = lines(v["warnings"])
        if e.isEmpty && w.isEmpty { return "OK: no problems." }
        var out: [String] = []
        if !e.isEmpty { out.append("\(e.count) error(s):"); out += e.map { "  ✗ \($0)" } }
        if !w.isEmpty { out.append("\(w.count) warning(s):"); out += w.map { "  ! \($0)" } }
        return out.joined(separator: "\n")
    }
}
