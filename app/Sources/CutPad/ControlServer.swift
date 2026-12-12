// CutPad Control API server (spec/SPEC.md §9): a Unix domain socket that AI agents, scripts
// and the `cutpad` CLI use to read and edit profiles in the running app.
//
// Hook (one line, after the model starts, e.g. in AppDelegate.applicationDidFinishLaunching):
//
//     ControlServer.shared.start(model: AppDelegate.model)
//
// and in applicationWillTerminate:  ControlServer.shared.stop()
//
// Socket: ~/Library/Application Support/CutPad/control.sock (override: env CUTPAD_CONTROL_SOCKET).
// Mode 0600, owner only. No network listening. A stale socket file is removed at start; if
// another live CutPad already answers on the path, start() leaves it alone and returns false.
//
// Framing: one JSON object per line (UTF-8, "\n"). Requests over `maxRequestBytes` (4 MB) are
// refused (-32600) and the connection is closed. Malformed JSON → -32700.
//
//     printf '{"id":1,"method":"status"}\n' | nc -U ~/Library/Application\ Support/CutPad/control.sock
//     printf '{"id":2,"method":"slots.set","params":{"profile":"desktop","slot":1,"preset":"media.playpause"}}\n' \
//         | nc -U ~/Library/Application\ Support/CutPad/control.sock
//
// Threading: all socket I/O runs on one private serial queue driven by DispatchSources (accept,
// read, and a write source only while a reply is backed up), so the idle cost is zero: no
// timers, no polling. Each request hops to the main actor (ControlMethods), so edits go through
// ProfileStore like UI edits (live editor, autosave, auto-sync). Requests from one client are
// answered in order, one at a time; different clients interleave.
import Darwin
import Foundation

final class ControlServer: @unchecked Sendable {
    static let shared = ControlServer()

    static let maxRequestBytes = 4 * 1024 * 1024
    static let maxClients = 32
    /// Lines buffered per client before reading pauses (backpressure).
    static let maxQueuedLines = 16
    /// A client that stops reading its replies is dropped past this.
    static let maxOutputBytes = 64 * 1024 * 1024

    private let queue = DispatchQueue(label: "cutpad.control", qos: .userInitiated)
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clients: [Int: Client] = [:]
    private var nextClientID = 1
    private var methods: ControlMethods?
    private(set) var socketPath: String?

    init() {}

    static var defaultSocketPath: String {
        if let p = ProcessInfo.processInfo.environment["CUTPAD_CONTROL_SOCKET"], !p.isEmpty {
            return (p as NSString).expandingTildeInPath
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("CutPad/control.sock").path
    }

    var isRunning: Bool { queue.sync { listenFD >= 0 } }

    // MARK: Lifecycle

    /// Starts listening (idempotent). Returns false if the socket couldn't be created.
    @MainActor
    @discardableResult
    func start(model: AppModel, path: String? = nil) -> Bool {
        let path = path ?? Self.defaultSocketPath
        let m = ControlMethods(model: model)
        return queue.sync { () -> Bool in
            if listenFD >= 0 { return true }
            methods = m
            switch Self.makeListener(path: path) {
            case .failure(let e):
                Self.log("control socket not started: \(e.message)")
                methods = nil
                return false
            case .success(let fd):
                listenFD = fd
                socketPath = path
                let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
                src.setEventHandler { [weak self] in self?.acceptAll() }
                src.setCancelHandler { Darwin.close(fd) }
                src.resume()
                acceptSource = src
                return true
            }
        }
    }

    /// Stops listening, drops every client and removes the socket file.
    func stop() {
        queue.sync {
            guard listenFD >= 0 else { return }
            acceptSource?.cancel(); acceptSource = nil
            listenFD = -1
            for c in clients.values { c.close() }
            clients.removeAll()
            if let p = socketPath { unlink(p) }
            socketPath = nil
            methods = nil
        }
    }

    // MARK: Socket setup

    struct SockError: Error { let message: String }

    /// sockaddr_un in a 256-byte buffer: macOS accepts paths longer than sun_path's 104 bytes
    /// when sun_len says so (up to 253), which scratch paths in tests need.
    static func withAddress<R>(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> R) -> R? {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count <= 252 else { return nil }
        var buf = [UInt8](repeating: 0, count: 256)
        let len = 2 + bytes.count + 1
        buf[0] = UInt8(len)
        buf[1] = UInt8(AF_UNIX)
        buf.replaceSubrange(2..<(2 + bytes.count), with: bytes)
        return buf.withUnsafeBytes { body($0.baseAddress!.assumingMemoryBound(to: sockaddr.self), socklen_t(len)) }
    }

    /// True if something accepts connections on `path` right now.
    static func isLive(_ path: String) -> Bool {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }
        return withAddress(path) { connect(fd, $0, $1) } == 0
    }

    private static func makeListener(path: String) -> Result<Int32, SockError> {
        let fm = FileManager.default
        let dir = (path as NSString).deletingLastPathComponent
        do { try fm.createDirectory(atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { return .failure(SockError(message: "can't create \(dir): \(error.localizedDescription)")) }

        var st = stat()
        if lstat(path, &st) == 0 {
            guard (st.st_mode & S_IFMT) == S_IFSOCK else {
                return .failure(SockError(message: "\(path) exists and is not a socket; not touching it"))
            }
            if isLive(path) { return .failure(SockError(message: "another CutPad is already listening on \(path)")) }
            unlink(path)    // stale
        }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return .failure(SockError(message: "socket: \(errnoString())")) }
        func fail(_ what: String) -> Result<Int32, SockError> {
            let m = "\(what): \(errnoString())"
            Darwin.close(fd)
            return .failure(SockError(message: m))
        }
        _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
        guard let b = withAddress(path, { bind(fd, $0, $1) }) else {
            Darwin.close(fd); return .failure(SockError(message: "socket path too long: \(path)"))
        }
        if b != 0 { return fail("bind \(path)") }
        // Owner only, set before listen(): nobody can connect until then.
        if chmod(path, 0o600) != 0 { unlink(path); return fail("chmod") }
        if fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != 0 { unlink(path); return fail("fcntl") }
        if listen(fd, 16) != 0 { unlink(path); return fail("listen") }
        return .success(fd)
    }

    static func errnoString() -> String { String(cString: strerror(errno)) }

    static func log(_ s: String) {
        if ProcessInfo.processInfo.environment["CUTPAD_DEBUG"] != nil {
            try? FileHandle.standardError.write(contentsOf: Data("control: \(s)\n".utf8))
        }
    }

    // MARK: Clients (all on `queue`)

    private func acceptAll() {
        while listenFD >= 0 {
            let fd = accept(listenFD, nil, nil)
            if fd < 0 { return }    // EAGAIN or error: wait for the next event
            _ = fcntl(fd, F_SETFD, FD_CLOEXEC)
            var one: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            // Belt and braces: only our own user (the socket is 0600 anyway).
            var uid: uid_t = 0, gid: gid_t = 0
            if getpeereid(fd, &uid, &gid) != 0 || uid != getuid() { Darwin.close(fd); continue }
            if clients.count >= Self.maxClients {
                let msg = Self.encodeError(id: nil, code: 4, message: "too many clients", details: nil)
                _ = msg.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                Darwin.close(fd)
                continue
            }
            let id = nextClientID; nextClientID += 1
            let c = Client(id: id, fd: fd, server: self)
            clients[id] = c
            c.startReading()
        }
    }

    fileprivate func removeClient(_ id: Int) { clients[id] = nil }

    /// Runs one request line on the main actor; `done` gets the reply bytes back on `queue`.
    fileprivate func dispatch(_ line: Data, _ done: @escaping (Data) -> Void) {
        guard let methods else { return }
        let q = queue
        // Parse off the main thread.
        let parsed: ControlRequest
        switch ControlRequest.parse(line) {
        case .failure(let e):
            let out = Self.encodeError(id: e.id, code: e.code, message: e.message, details: e.details)
            done(out); return
        case .success(let r): parsed = r
        }
        let box = UncheckedBox(parsed)
        let doneBox = UncheckedBox(done)
        Task { @MainActor in
            let reply = await methods.handle(box.value)
            q.async { doneBox.value(reply) }
        }
    }

    // MARK: Encoding

    static func encode(_ obj: [String: Any]) -> Data {
        var d = (try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes, .sortedKeys, .fragmentsAllowed]))
            ?? Data(#"{"id":null,"error":{"code":-32603,"message":"could not encode the reply"}}"#.utf8)
        d.append(0x0A)
        return d
    }

    static func encodeError(id: Any?, code: Int, message: String, details: Any?) -> Data {
        var err: [String: Any] = ["code": code, "message": message]
        if let details { err["details"] = details }
        return encode(["id": id ?? NSNull(), "error": err])
    }

    // MARK: Client

    private final class Client {
        let id: Int
        let fd: Int32
        unowned let server: ControlServer
        private var readSource: DispatchSourceRead?
        private var writeSource: DispatchSourceWrite?
        private var readSuspended = false
        private var inBuf = Data()
        private var scanFrom = 0
        private var lines: [Data] = []
        private var inFlight = false
        private var out = Data()
        private var eof = false
        private var closing = false     // stop reading; close once `out` is flushed
        private var closed = false
        private var openSources = 0
        private var chunk = [UInt8](repeating: 0, count: 65536)

        init(id: Int, fd: Int32, server: ControlServer) { self.id = id; self.fd = fd; self.server = server }

        func startReading() {
            let r = DispatchSource.makeReadSource(fileDescriptor: fd, queue: server.queue)
            r.setEventHandler { [weak self] in self?.readAvailable() }
            r.setCancelHandler { self.sourceCancelled() }    // strong: closes the fd even after removal
            openSources += 1
            readSource = r
            r.resume()
        }

        private func sourceCancelled() {
            openSources -= 1
            if openSources == 0 { Darwin.close(fd) }
        }

        private func readAvailable() {
            guard !closed, !closing else { return }
            while true {
                let n = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
                if n > 0 {
                    inBuf.append(contentsOf: chunk[0..<n])
                    splitLines()
                    if closing { return }
                    continue
                }
                if n == 0 { eof = true; pauseReading(); break }
                if errno == EAGAIN || errno == EINTR { break }
                close(); return
            }
            if eof, !inBuf.isEmpty {
                // Last request without a trailing newline.
                let rest = inBuf; inBuf.removeAll(); scanFrom = 0
                if !rest.allSatisfy({ $0 == 0x20 || $0 == 0x0D || $0 == 0x09 }) { lines.append(rest) }
            }
            if lines.count >= ControlServer.maxQueuedLines { pauseReading() }
            pump()
        }

        private func splitLines() {
            var start = inBuf.startIndex
            var searchFrom = inBuf.startIndex + scanFrom
            while let nl = inBuf[searchFrom...].firstIndex(of: 0x0A) {
                var line = inBuf[start..<nl]
                start = nl + 1
                searchFrom = start
                if line.last == 0x0D { line = line.dropLast() }
                if line.count > ControlServer.maxRequestBytes { refuseTooLarge(); return }
                if !line.allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { lines.append(Data(line)) }
            }
            if start > inBuf.startIndex { inBuf = Data(inBuf[start...]) }
            scanFrom = inBuf.count
            if inBuf.count > ControlServer.maxRequestBytes { refuseTooLarge() }
        }

        private func refuseTooLarge() {
            inBuf.removeAll(); scanFrom = 0
            lines.removeAll()
            closing = true
            pauseReading()
            send(ControlServer.encodeError(id: nil, code: -32600,
                                           message: "request larger than \(ControlServer.maxRequestBytes) bytes", details: nil))
        }

        private func pauseReading() {
            guard !readSuspended, let r = readSource else { return }
            r.suspend(); readSuspended = true
        }

        private func resumeReading() {
            guard readSuspended, !eof, !closing, let r = readSource else { return }
            r.resume(); readSuspended = false
        }

        /// Runs the next queued request (one at a time per client, so replies keep their order).
        private func pump() {
            guard !closed, !closing, !inFlight else { return }
            guard !lines.isEmpty else {
                if eof { closing = true; finishIfFlushed() }
                return
            }
            let line = lines.removeFirst()
            inFlight = true
            if lines.count < ControlServer.maxQueuedLines / 2 { resumeReading() }
            server.dispatch(line) { [weak self] reply in
                guard let self, !self.closed else { return }
                self.inFlight = false
                self.send(reply)
                self.pump()
            }
        }

        func send(_ data: Data) {
            guard !closed else { return }
            out.append(data)
            if out.count > ControlServer.maxOutputBytes { close(); return }
            flush()
        }

        private func flush() {
            while !out.isEmpty {
                let n = out.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
                if n > 0 { out.removeSubrange(out.startIndex..<(out.startIndex + n)); out = Data(out); continue }
                if n < 0 && (errno == EAGAIN || errno == EINTR) {
                    if writeSource == nil {
                        let w = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: server.queue)
                        w.setEventHandler { [weak self] in self?.flush() }
                        w.setCancelHandler { self.sourceCancelled() }
                        openSources += 1
                        writeSource = w
                        w.resume()
                    }
                    return
                }
                close(); return
            }
            writeSource?.cancel(); writeSource = nil
            finishIfFlushed()
        }

        private func finishIfFlushed() {
            if closing, out.isEmpty, !inFlight { close() }
        }

        func close() {
            guard !closed else { return }
            closed = true
            writeSource?.cancel(); writeSource = nil
            if let r = readSource {
                if readSuspended { r.resume(); readSuspended = false }
                r.cancel()
            }
            readSource = nil
            if openSources == 0 { Darwin.close(fd) }
            server.removeClient(id)
        }
    }
}

/// Moves a non-Sendable value across an isolation hop we know is safe (handed over, not shared).
struct UncheckedBox<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}

// MARK: - Request parsing

struct ControlRequest {
    let id: Any?           // Int, String or nil (echoed back as-is)
    let method: String
    let params: [String: Any]

    struct ParseError: Error { let id: Any?; let code: Int; let message: String; let details: Any? }

    static func parse(_ line: Data) -> Result<ControlRequest, ParseError> {
        let obj: Any
        do { obj = try JSONSerialization.jsonObject(with: line, options: []) } catch {
            return .failure(ParseError(id: nil, code: -32700, message: "parse error: not valid JSON", details: nil))
        }
        guard let dict = obj as? [String: Any] else {
            return .failure(ParseError(id: nil, code: -32600, message: "request must be a JSON object", details: nil))
        }
        let rawID = dict["id"]
        var id: Any? = nil
        if let s = rawID as? String { id = s }
        else if let n = rawID as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() { id = n }
        else if rawID != nil, !(rawID is NSNull) {
            return .failure(ParseError(id: nil, code: -32600, message: "id must be an integer or a string", details: nil))
        }
        guard let method = dict["method"] as? String, !method.isEmpty else {
            return .failure(ParseError(id: id, code: -32600, message: "missing \"method\"", details: nil))
        }
        let p = dict["params"]
        if p != nil, !(p is NSNull), !(p is [String: Any]) {
            return .failure(ParseError(id: id, code: -32602, message: "params must be an object", details: nil))
        }
        return .success(ControlRequest(id: id, method: method, params: (p as? [String: Any]) ?? [:]))
    }
}
