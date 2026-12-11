// Client for CutPad.app's control socket (spec §9): one JSON object per line over a Unix
// domain socket. Launches the app if nothing is listening on the default socket.
import Darwin
import Foundation

/// An error from the app (`{"error":{code,message,details}}`) or from talking to it.
struct ControlError: Error {
    var code: Int
    var message: String
    var details: JSON? = nil

    // Server-side codes from §9.
    static let unknownMethod = -32601
    static let badParams = -32602
    static let notFound = 1
    static let validation = 2
    static let padNotConnected = 3
    static let busy = 4
    // Client-side.
    static let connection = -1000
    static let usage = -1001

    /// Problems listed in `details` (validation errors are a list of strings or objects).
    var detailLines: [String] {
        guard let d = details else { return [] }
        if let a = d.array {
            return a.map(Render.problem)
        }
        if let s = d.string { return [s] }
        if d.isNull { return [] }
        return [d.serialized()]
    }

    var fullMessage: String {
        let lines = detailLines.filter { !message.hasSuffix($0) }
        // A list of names (valid ids, methods, settings) reads better on one line.
        if lines.count > 3, lines.allSatisfy({ !$0.contains(" ") && $0.count <= 40 }) {
            return message + "\n  valid: " + lines.joined(separator: ", ")
        }
        let shown = lines.prefix(20).map { "  - \($0)" }
        let more = lines.count > 20 ? ["  … \(lines.count - 20) more"] : []
        return ([message] + shown + more).joined(separator: "\n")
    }

    var json: JSON {
        var o: JSON = .object([("code", JSON(code)), ("message", JSON(message))])
        if let d = details { o["details"] = d }
        return o
    }
}

final class ControlClient {
    static let bundleID = "com.cutpad.app"

    let socketPath: String
    /// True when the path came from CUTPAD_CONTROL_SOCKET; then the app is never launched,
    /// because a freshly launched app listens on the default path, not the override.
    let isOverride: Bool
    var timeout: TimeInterval = 60
    private var fd: Int32 = -1
    private var buffer: [UInt8] = []
    private var nextID = 1

    init() {
        let env = ProcessInfo.processInfo.environment
        if let p = env["CUTPAD_CONTROL_SOCKET"], !p.isEmpty {
            socketPath = (p as NSString).expandingTildeInPath
            isOverride = true
        } else {
            socketPath = ControlClient.defaultSocketPath
            isOverride = false
        }
    }

    static var defaultSocketPath: String {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("CutPad/control.sock").path
    }

    deinit { close() }

    func close() {
        if fd >= 0 { Darwin.close(fd); fd = -1 }
        buffer.removeAll()
    }

    // MARK: Connecting

    /// Connects, launching the app and waiting up to ~5 s if the default socket isn't live.
    func connect() throws {
        if fd >= 0 { return }
        if let s = tryConnect() { fd = s; return }
        let env = ProcessInfo.processInfo.environment
        let mayLaunch = !isOverride && env["CUTPAD_NO_LAUNCH"].map { $0.isEmpty || $0 == "0" } ?? true
        if mayLaunch {
            launchApp()
            let deadline = Date().addingTimeInterval(5.5)
            while Date() < deadline {
                usleep(150_000)
                if let s = tryConnect() { fd = s; return }
            }
            throw ControlError(code: ControlError.connection, message:
                "CutPad.app is not responding on \(display(socketPath)). Tried to launch it (open -g -b \(ControlClient.bundleID)) "
                + "and waited 5 s. Is CutPad installed (app/build_app.sh --install) and a version with the control API?")
        }
        throw ControlError(code: ControlError.connection, message:
            "can't connect to CutPad at \(display(socketPath))"
            + (isOverride ? " (from CUTPAD_CONTROL_SOCKET; the app is not launched for a custom socket)" : " (CUTPAD_NO_LAUNCH is set)")
            + ". Start CutPad.app and try again.")
    }

    private func display(_ p: String) -> String {
        let home = NSHomeDirectory()
        return p.hasPrefix(home + "/") ? "~" + p.dropFirst(home.count) : p
    }

    private func launchApp() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-g", "-b", ControlClient.bundleID]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch {}
    }

    /// One connect attempt. sun_path holds 104 bytes, so a longer path is reached relative to
    /// its directory (chdir, connect, chdir back).
    private func tryConnect() -> Int32? {
        let s = socket(AF_UNIX, SOCK_STREAM, 0)
        guard s >= 0 else { return nil }
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        var target = socketPath
        var oldCwd: String? = nil
        let maxLen = MemoryLayout.size(ofValue: sockaddr_un().sun_path) - 1
        if target.utf8.count > maxLen {
            let dir = (target as NSString).deletingLastPathComponent
            oldCwd = FileManager.default.currentDirectoryPath
            guard chdir(dir) == 0 else { Darwin.close(s); return nil }
            target = (target as NSString).lastPathComponent
        }
        defer { if let o = oldCwd { _ = chdir(o) } }
        guard target.utf8.count <= maxLen else { Darwin.close(s); return nil }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            let b = Array(target.utf8)
            raw.copyBytes(from: b)
            raw[b.count] = 0
        }
        addr.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(s, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if rc != 0 { Darwin.close(s); return nil }
        return s
    }

    // MARK: Calls

    /// Sends one request and returns its `result`, or throws the server's error.
    /// Reconnects once if the connection was dropped (e.g. the app restarted).
    func call(_ method: String, _ params: JSON? = nil) throws -> JSON {
        let wasConnected = fd >= 0
        do {
            return try callOnce(method, params)
        } catch let e as ControlError where e.code == ControlError.connection && wasConnected && fd < 0 {
            return try callOnce(method, params)
        }
    }

    private func callOnce(_ method: String, _ params: JSON?) throws -> JSON {
        try connect()
        let id = nextID; nextID += 1
        var req: JSON = .object([("id", JSON(id)), ("method", JSON(method))])
        if let p = params { req["params"] = p }
        var line = Array(req.serialized().utf8)
        line.append(0x0A)
        try send(line)
        while true {
            let respLine = try readLine()
            guard !respLine.isEmpty else { continue }
            let resp: JSON
            do { resp = try JSON.parse(respLine) } catch {
                throw ControlError(code: ControlError.connection, message: "bad response from CutPad: \(error)")
            }
            // Ignore anything that isn't the reply to this request (e.g. future notifications).
            if let rid = resp["id"], rid != JSON(id), !(rid.string == String(id)) { continue }
            if let err = resp["error"], !err.isNull {
                throw ControlError(code: err["code"]?.int ?? 1,
                                   message: err["message"]?.string ?? "unknown error",
                                   details: err["details"].flatMap { $0.isNull ? nil : $0 })
            }
            return resp["result"] ?? .null
        }
    }

    private func send(_ bytes: [UInt8]) throws {
        var off = 0
        while off < bytes.count {
            let n = bytes[off...].withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                close()
                throw ControlError(code: ControlError.connection, message: "lost connection to CutPad (write failed)")
            }
            off += n
        }
    }

    private func readLine() throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[..<nl], as: UTF8.self)
                buffer.removeSubrange(...nl)
                return line
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                close()
                throw ControlError(code: ControlError.busy, message: "timed out waiting for CutPad to answer")
            }
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let pr = poll(&pfd, 1, Int32(min(remaining, 1) * 1000))
            if pr < 0 && errno != EINTR {
                close()
                throw ControlError(code: ControlError.connection, message: "lost connection to CutPad")
            }
            if pr <= 0 { continue }
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 {
                close()
                throw ControlError(code: ControlError.connection, message: "CutPad closed the connection")
            }
            buffer.append(contentsOf: chunk[..<n])
        }
    }
}

/// Writes to stdout/stderr with write(2): a closed pipe (`cutpad … | head`) ends the process
/// quietly instead of raising an Objective-C exception the way FileHandle.write does.
enum Out {
    static func write(_ s: String, fd: Int32 = STDOUT_FILENO) {
        var bytes = Array(s.utf8)[...]
        while !bytes.isEmpty {
            let n = bytes.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
            if n < 0 {
                if errno == EINTR { continue }
                if errno == EPIPE { exit(0) }
                return
            }
            bytes = bytes.dropFirst(n)
        }
    }
    static func line(_ s: String) { write(s + "\n") }
    static func err(_ s: String) { write(s + "\n", fd: STDERR_FILENO) }
}
