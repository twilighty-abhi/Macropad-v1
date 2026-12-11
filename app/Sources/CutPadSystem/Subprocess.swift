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

        let lock = NSLock()
        var outData = Data(), errData = Data()
        let readers = DispatchGroup()
        for (pipe, isOut) in [(outPipe, true), (errPipe, false)] {
            readers.enter()
            DispatchQueue.global(qos: .utility).async {
                let d = pipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock()
                if isOut { outData = d } else { errData = d }
                lock.unlock()
                readers.leave()
            }
        }

        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        do {
            try p.run()
        } catch {
            try? outPipe.fileHandleForWriting.close()
            try? errPipe.fileHandleForWriting.close()
            return SubprocessResult(status: -1, stdout: "", stderr: "", timedOut: false,
                                    launchError: error.localizedDescription)
        }
        if let inPipe, let stdin {
            let h = inPipe.fileHandleForWriting
            DispatchQueue.global(qos: .utility).async {
                try? h.write(contentsOf: Data(stdin.utf8))
                try? h.close()
            }
        }

        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            if done.wait(timeout: .now() + 1) == .timedOut {
                kill(p.processIdentifier, SIGKILL)
                _ = done.wait(timeout: .now() + 1)
            }
        }
        // Grandchildren may keep the pipes open; don't hang on them.
        _ = readers.wait(timeout: .now() + 1)
        lock.lock()
        let out = String(decoding: outData, as: UTF8.self)
        let err = String(decoding: errData, as: UTF8.self)
        lock.unlock()
        return SubprocessResult(status: p.isRunning ? -1 : p.terminationStatus,
                                stdout: out, stderr: err, timedOut: timedOut, launchError: nil)
    }
}
