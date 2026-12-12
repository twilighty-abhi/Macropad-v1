// Run a child process off the main thread with a timeout.
import Foundation

struct SubprocessResult {
    var status: Int32
    var stdout: String
    var stderr: String
    var timedOut: Bool
    var launchError: String?

    /// nil on success, else a short error message.
    func shortError(_ what: String) -> String? {
        if let launchError { return "\(what): \(launchError)" }
        if timedOut { return "\(what): timed out" }
        if status == 0 { return nil }
        let msg = (stderr.isEmpty ? stdout : stderr)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: .newlines).last ?? ""
        let short = msg.count > 120 ? String(msg.prefix(117)) + "..." : msg
        return short.isEmpty ? "\(what): exit \(status)" : "\(what): exit \(status): \(short)"
    }
}

enum Subprocess {
    static func run(_ path: String, _ args: [String], stdin: String? = nil,
                    timeout: TimeInterval) async -> SubprocessResult {
        await withCheckedContinuation { (cont: CheckedContinuation<SubprocessResult, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: runBlocking(path, args, stdin: stdin, timeout: timeout))
            }
        }
    }

    /// How long to keep collecting output after the child exited (a backgrounded grandchild,
    /// e.g. shell `foo &`, inherits the pipes and may hold them open indefinitely).
    static let drainGrace: TimeInterval = 1

    static func runBlocking(_ path: String, _ args: [String], stdin: String?,
                            timeout: TimeInterval) -> SubprocessResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let outPipe = Pipe(), errPipe = Pipe()
        p.standardOutput = outPipe
        p.standardError = errPipe
        let inPipe: Pipe? = stdin == nil ? nil : Pipe()
        if let inPipe { p.standardInput = inPipe } else { p.standardInput = FileHandle.nullDevice }

        // Readers are dispatch-source driven (readabilityHandler), so no thread ever blocks on a
        // pipe that a grandchild keeps open; see detach() below for what happens after the grace.
        let out = PipeCollector(outPipe.fileHandleForReading)
        let err = PipeCollector(errPipe.fileHandleForReading)

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do {
            try p.run()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            out.close(); err.close()
            return SubprocessResult(status: -1, stdout: "", stderr: "", timedOut: false,
                                    launchError: error.localizedDescription)
        }
        // (Process closes the parent's copies of the child's pipe ends after launch.)
        if let inPipe, let stdin {
            let h = inPipe.fileHandleForWriting
            // The child may exit without reading stdin: get EPIPE instead of a process-killing SIGPIPE.
            _ = fcntl(h.fileDescriptor, F_SETNOSIGPIPE, 1)
            DispatchQueue.global(qos: .utility).async {
                try? h.write(contentsOf: Data(stdin.utf8))
                try? h.close()
            }
        }

        var timedOut = false
        if done.wait(timeout: .now() + max(0, timeout)) == .timedOut {
            timedOut = true
            // Take the child's own children down too (they'd otherwise outlive a hung command
            // and keep the pipes open). Only on timeout: on a normal exit, things the command
            // deliberately backgrounded (`open -a X &`) are left alone.
            let tree = descendants(of: p.processIdentifier)
            p.terminate()
            for pid in tree { kill(pid, SIGTERM) }
            if done.wait(timeout: .now() + 1) == .timedOut {
                kill(p.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 1)
            }
            for pid in tree { kill(pid, SIGKILL) }
        }
        let deadline = DispatchTime.now() + drainGrace
        _ = out.finished.wait(timeout: deadline)
        _ = err.finished.wait(timeout: deadline)
        return SubprocessResult(status: p.isRunning ? -1 : p.terminationStatus,
                                stdout: String(decoding: out.detach(), as: UTF8.self),
                                stderr: String(decoding: err.detach(), as: UTF8.self),
                                timedOut: timedOut, launchError: nil)
    }

    /// All live descendants of `pid` (children first found, depth-first), at most 256.
    static func descendants(of pid: pid_t) -> [pid_t] {
        var out: [pid_t] = []
        var stack = [pid]
        while let parent = stack.popLast(), out.count < 256 {
            var buf = [pid_t](repeating: 0, count: 128)
            let n = buf.withUnsafeMutableBytes { proc_listchildpids(parent, $0.baseAddress, Int32($0.count)) }
            guard n > 0 else { continue }
            for c in buf.prefix(min(Int(n), buf.count)) where c > 0 && !out.contains(c) {
                out.append(c)
                stack.append(c)
            }
        }
        return out
    }
}

/// Collects one pipe's output without blocking a thread. After detach() it keeps draining
/// (discarding) until EOF and then closes the fd, so a backgrounded grandchild that still
/// writes doesn't get SIGPIPE, while nothing is retained but the fd and its dispatch source.
private final class PipeCollector: @unchecked Sendable {
    private let h: FileHandle
    private let lock = NSLock()
    private var data = Data()
    private var keep = true
    private var closed = false
    /// Signalled once at EOF.
    let finished = DispatchSemaphore(value: 0)
    /// Output beyond this is dropped (a chatty command must not grow memory without bound).
    static let maxBytes = 4 << 20

    init(_ h: FileHandle) {
        self.h = h
        h.readabilityHandler = { [self] fh in
            let d = fh.availableData
            if d.isEmpty { eof(); return }
            lock.withLock {
                if keep, data.count < Self.maxBytes { data.append(d.prefix(Self.maxBytes - data.count)) }
            }
        }
    }

    private func eof() {
        close()
        finished.signal()
    }

    func close() {
        let first = lock.withLock { () -> Bool in
            defer { closed = true }
            return !closed
        }
        guard first else { return }
        h.readabilityHandler = nil
        try? h.close()
    }

    /// What was read so far; later output is discarded.
    func detach() -> Data {
        lock.withLock { keep = false; let d = data; data = Data(); return d }
    }
}
