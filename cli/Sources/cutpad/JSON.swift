// A small JSON value type that keeps object key order (so profiles print in schema order),
// with a strict parser and a compact or pretty serializer.
import Foundation

enum JSON: Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([(String, JSON)])

    static func == (a: JSON, b: JSON) -> Bool {
        switch (a, b) {
        case (.null, .null): return true
        case let (.bool(x), .bool(y)): return x == y
        case let (.number(x), .number(y)): return x == y
        case let (.string(x), .string(y)): return x == y
        case let (.array(x), .array(y)): return x == y
        case let (.object(x), .object(y)):
            return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    // MARK: Access

    subscript(key: String) -> JSON? {
        get {
            if case let .object(kv) = self { return kv.first { $0.0 == key }?.1 }
            return nil
        }
        set {
            guard case var .object(kv) = self else { return }
            if let i = kv.firstIndex(where: { $0.0 == key }) {
                if let v = newValue { kv[i].1 = v } else { kv.remove(at: i) }
            } else if let v = newValue {
                kv.append((key, v))
            }
            self = .object(kv)
        }
    }

    subscript(index: Int) -> JSON? {
        if case let .array(a) = self, a.indices.contains(index) { return a[index] }
        return nil
    }

    var string: String? { if case let .string(s) = self { return s }; return nil }
    var bool: Bool? { if case let .bool(b) = self { return b }; return nil }
    var number: Double? { if case let .number(n) = self { return n }; return nil }
    var int: Int? { number.flatMap { $0 == $0.rounded() && abs($0) < 1e15 ? Int($0) : nil } }
    var array: [JSON]? { if case let .array(a) = self { return a }; return nil }
    var object: [(String, JSON)]? { if case let .object(o) = self { return o }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }

    /// Display text for scalars ("" for null).
    var text: String {
        switch self {
        case .null: return ""
        case let .bool(b): return b ? "yes" : "no"
        case let .number(n): return JSON.formatNumber(n)
        case let .string(s): return s
        default: return serialized()
        }
    }

    init(_ s: String) { self = .string(s) }
    init(_ i: Int) { self = .number(Double(i)) }
    init(_ b: Bool) { self = .bool(b) }
    init(_ kv: KeyValuePairs<String, JSON>) { self = .object(kv.map { ($0.key, $0.value) }) }

    // MARK: Serialize

    func serialized(pretty: Bool = false) -> String {
        var out = ""
        write(&out, pretty: pretty, indent: 0)
        return out
    }

    private func write(_ out: inout String, pretty: Bool, indent: Int) {
        switch self {
        case .null: out += "null"
        case let .bool(b): out += b ? "true" : "false"
        case let .number(n): out += JSON.formatNumber(n)
        case let .string(s): JSON.quote(s, into: &out)
        case let .array(a):
            if a.isEmpty { out += "[]"; return }
            // Short arrays of scalars stay on one line (key chords, app lists).
            let inline = pretty && a.count <= 8 && a.allSatisfy { $0.isScalar }
            out += "["
            for (i, v) in a.enumerated() {
                if i > 0 { out += inline || !pretty ? (pretty ? ", " : ",") : "," }
                if pretty && !inline { out += "\n" + String(repeating: "  ", count: indent + 1) }
                v.write(&out, pretty: pretty, indent: indent + 1)
            }
            if pretty && !inline { out += "\n" + String(repeating: "  ", count: indent) }
            out += "]"
        case let .object(kv):
            if kv.isEmpty { out += "{}"; return }
            // Small flat objects (actions) stay on one line.
            if pretty, indent > 0, kv.count <= 4, kv.allSatisfy({ $0.1.isScalar || ($0.1.array?.allSatisfy { $0.isScalar } ?? false) }) {
                let flat = kv.map { k, v -> String in
                    var s = ""; JSON.quote(k, into: &s); return s + ": " + v.serialized(pretty: true)
                }.joined(separator: ", ")
                if flat.count <= 72 { out += "{" + flat + "}"; return }
            }
            out += "{"
            for (i, (k, v)) in kv.enumerated() {
                if i > 0 { out += "," }
                if pretty { out += "\n" + String(repeating: "  ", count: indent + 1) }
                JSON.quote(k, into: &out)
                out += pretty ? ": " : ":"
                v.write(&out, pretty: pretty, indent: indent + 1)
            }
            if pretty { out += "\n" + String(repeating: "  ", count: indent) }
            out += "}"
        }
    }

    private var isScalar: Bool {
        switch self { case .array, .object: return false; default: return true }
    }

    static func formatNumber(_ n: Double) -> String {
        if n.isNaN || n.isInfinite { return "null" }
        if n == n.rounded() && abs(n) < 1e15 { return String(Int64(n)) }
        return String(n)
    }

    private static func quote(_ s: String, into out: inout String) {
        out += "\""
        for u in s.unicodeScalars {
            switch u {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            case _ where u.value < 0x20:
                out += String(format: "\\u%04x", u.value)
            default: out.unicodeScalars.append(u)
            }
        }
        out += "\""
    }

    // MARK: Parse

    struct ParseError: Error, CustomStringConvertible {
        let message: String
        let offset: Int
        var description: String { "invalid JSON at byte \(offset): \(message)" }
    }

    static func parse(_ text: String) throws -> JSON {
        var p = Parser(bytes: Array(text.utf8))
        p.skipWS()
        let v = try p.value(depth: 0)
        p.skipWS()
        if p.i != p.bytes.count { throw ParseError(message: "trailing characters", offset: p.i) }
        return v
    }

    static func parse(_ data: Data) throws -> JSON {
        guard let s = String(data: data, encoding: .utf8) else {
            throw ParseError(message: "not UTF-8", offset: 0)
        }
        return try parse(s)
    }

    private struct Parser {
        let bytes: [UInt8]
        var i = 0

        mutating func skipWS() {
            while i < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[i]) { i += 1 }
        }

        func fail(_ m: String) -> ParseError { ParseError(message: m, offset: i) }

        mutating func value(depth: Int) throws -> JSON {
            guard depth < 200 else { throw fail("nested too deeply") }
            guard i < bytes.count else { throw fail("unexpected end") }
            switch bytes[i] {
            case UInt8(ascii: "{"):
                i += 1; skipWS()
                var kv: [(String, JSON)] = []
                if i < bytes.count, bytes[i] == UInt8(ascii: "}") { i += 1; return .object(kv) }
                while true {
                    skipWS()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: "\"") else { throw fail("expected a string key") }
                    let k = try string()
                    skipWS()
                    guard i < bytes.count, bytes[i] == UInt8(ascii: ":") else { throw fail("expected ':'") }
                    i += 1; skipWS()
                    let v = try value(depth: depth + 1)
                    if let j = kv.firstIndex(where: { $0.0 == k }) { kv[j].1 = v } else { kv.append((k, v)) }
                    skipWS()
                    guard i < bytes.count else { throw fail("unexpected end in object") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "}") { i += 1; return .object(kv) }
                    throw fail("expected ',' or '}'")
                }
            case UInt8(ascii: "["):
                i += 1; skipWS()
                var a: [JSON] = []
                if i < bytes.count, bytes[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                while true {
                    skipWS()
                    a.append(try value(depth: depth + 1))
                    skipWS()
                    guard i < bytes.count else { throw fail("unexpected end in array") }
                    if bytes[i] == UInt8(ascii: ",") { i += 1; continue }
                    if bytes[i] == UInt8(ascii: "]") { i += 1; return .array(a) }
                    throw fail("expected ',' or ']'")
                }
            case UInt8(ascii: "\""):
                return .string(try string())
            case UInt8(ascii: "t"): try literal("true"); return .bool(true)
            case UInt8(ascii: "f"): try literal("false"); return .bool(false)
            case UInt8(ascii: "n"): try literal("null"); return .null
            default:
                return .number(try number())
            }
        }

        mutating func literal(_ s: String) throws {
            let u = Array(s.utf8)
            guard i + u.count <= bytes.count, Array(bytes[i..<i + u.count]) == u else { throw fail("unexpected token") }
            i += u.count
        }

        mutating func number() throws -> Double {
            let start = i
            if i < bytes.count, bytes[i] == UInt8(ascii: "-") { i += 1 }
            while i < bytes.count, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[i])
                    || [UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E"), UInt8(ascii: "+"), UInt8(ascii: "-")].contains(bytes[i]) {
                i += 1
            }
            guard i > start, let s = String(bytes: bytes[start..<i], encoding: .ascii), let d = Double(s) else {
                i = start
                throw fail("unexpected token")
            }
            return d
        }

        mutating func hex4() throws -> UInt32 {
            guard i + 4 <= bytes.count, let s = String(bytes: bytes[i..<i + 4], encoding: .ascii),
                  let v = UInt32(s, radix: 16) else { throw fail("bad \\u escape") }
            i += 4
            return v
        }

        mutating func string() throws -> String {
            i += 1 // opening quote
            var buf: [UInt8] = []
            while true {
                guard i < bytes.count else { throw fail("unterminated string") }
                let c = bytes[i]
                if c == UInt8(ascii: "\"") { i += 1; break }
                if c == UInt8(ascii: "\\") {
                    i += 1
                    guard i < bytes.count else { throw fail("bad escape") }
                    let e = bytes[i]; i += 1
                    switch e {
                    case UInt8(ascii: "\""): buf.append(0x22)
                    case UInt8(ascii: "\\"): buf.append(0x5C)
                    case UInt8(ascii: "/"): buf.append(0x2F)
                    case UInt8(ascii: "b"): buf.append(0x08)
                    case UInt8(ascii: "f"): buf.append(0x0C)
                    case UInt8(ascii: "n"): buf.append(0x0A)
                    case UInt8(ascii: "r"): buf.append(0x0D)
                    case UInt8(ascii: "t"): buf.append(0x09)
                    case UInt8(ascii: "u"):
                        var cp = try hex4()
                        if (0xD800...0xDBFF).contains(cp), i + 6 <= bytes.count,
                           bytes[i] == UInt8(ascii: "\\"), bytes[i + 1] == UInt8(ascii: "u") {
                            i += 2
                            let lo = try hex4()
                            cp = 0x10000 + ((cp - 0xD800) << 10) + (lo &- 0xDC00)
                        }
                        let scalar = Unicode.Scalar(cp) ?? "\u{FFFD}"
                        buf.append(contentsOf: Array(String(Character(scalar)).utf8))
                    default: throw fail("bad escape")
                    }
                    continue
                }
                buf.append(c); i += 1
            }
            guard let s = String(bytes: buf, encoding: .utf8) else { throw fail("invalid UTF-8 in string") }
            return s
        }
    }
}
