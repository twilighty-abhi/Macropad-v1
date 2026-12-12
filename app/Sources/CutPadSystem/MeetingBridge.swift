// Meeting bridge (spec/SPEC.md §6): a loopback WebSocket server that the CutPad browser
// extension connects to. The extension reports the real in-call mic/cam/hand state of
// Google Meet / Zoom web tabs and presses the site's buttons on command.
//
//   ws://127.0.0.1:47613/bridge   (port overridable with CUTPAD_BRIDGE_PORT)
//
// Only connections whose Origin starts with `chrome-extension://` are accepted (web pages
// can't forge Origin). Everything runs on the main queue.
import Combine
import Foundation
import Network

/// One tab's call state as last reported by the extension.
public struct MeetingCall: Equatable, Sendable {
    /// "<browser>:<tabId>", opaque; used to address commands.
    public var tab: String
    /// "meet" | "zoom" (other values passed through).
    public var site: String
    public var inCall: Bool
    /// "on" | "off" | "unknown"
    public var mic: String
    /// "on" | "off" | "unknown"
    public var cam: String
    /// "up" | "down" | "unknown"
    public var hand: String
    public var title: String
    public var visible: Bool
    /// Browser name from the client's hello (or the tab id prefix).
    public var browser: String
    /// When the extension last sent a state for this tab (optimistic updates don't touch it).
    public var updated: Date

    public var micOn: Bool? { mic == "on" ? true : (mic == "off" ? false : nil) }
    public var camOn: Bool? { cam == "on" ? true : (cam == "off" ? false : nil) }
    public var handUp: Bool? { hand == "up" ? true : (hand == "down" ? false : nil) }

    /// "Google Meet" / "Zoom".
    public var siteName: String {
        switch site {
        case "meet": return "Google Meet"
        case "zoom": return "Zoom"
        default: return site.isEmpty ? "Meeting" : site
        }
    }
    /// URL host the site corresponds to, for settings.meetingUrls lookups.
    public var siteHost: String? {
        switch site {
        case "meet": return "meet.google.com"
        case "zoom": return "zoom.us"
        default: return nil
        }
    }
}

/// A connected extension instance (one per browser profile/browser).
public struct BridgeClient: Identifiable, Equatable, Sendable {
    public let id: Int
    public var browser: String?
    public let connectedAt: Date
}

@MainActor
public final class MeetingBridge: ObservableObject {
    public static let defaultPort: UInt16 = 47613
    /// Error returned by meeting commands when no call is active (the app shows `NO CALL`).
    public static let noCallError = "no active call"
    /// Any extension ID passes the Origin check (it's loaded unpacked, so the ID varies), so
    /// bound what one misbehaving client can make us hold.
    static let maxConnections = 8
    static let maxTabsPerConnection = 16
    static let maxMessageSize = 64 << 10

    @Published public private(set) var clients: [BridgeClient] = [] { didSet { if clients != oldValue { didChange.send() } } }
    /// Most recently updated tab state with inCall == true (nil when none / all stale).
    @Published public private(set) var activeCall: MeetingCall? { didSet { if activeCall != oldValue { didChange.send() } } }
    /// True while the listener is bound and ready.
    @Published public private(set) var listening = false
    /// e.g. "Port 47613 is in use"; nil when fine.
    @Published public private(set) var lastError: String?

    /// Fires synchronously AFTER `clients` or `activeCall` changed (unlike `$x`, which fires on willSet).
    public let didChange = PassthroughSubject<Void, Never>()
    /// Optional log sink (the app mirrors it into the device console).
    public var onLog: ((String) -> Void)?

    public let port: UInt16
    public let staleTimeout: TimeInterval
    public let commandTimeout: TimeInterval
    public let retryInterval: TimeInterval
    /// A connection that hasn't sent a valid message by then is closed. Rejected handshakes
    /// (bad Origin) get a 400 but Network.framework keeps the socket open, so this also
    /// closes those; they never count as clients.
    public let identifyTimeout: TimeInterval

    public var clientCount: Int { clients.count }
    /// Distinct browser names of connected clients, in connection order.
    public var browsers: [String] {
        var seen: [String] = []
        for c in clients { if let b = c.browser, !seen.contains(b) { seen.append(b) } }
        return seen
    }

    public static var portFromEnvironment: UInt16 {
        ProcessInfo.processInfo.environment["CUTPAD_BRIDGE_PORT"].flatMap { UInt16($0) } ?? defaultPort
    }

    public init(port: UInt16? = nil, staleTimeout: TimeInterval = 15, commandTimeout: TimeInterval = 3,
                retryInterval: TimeInterval = 10, identifyTimeout: TimeInterval = 5) {
        self.port = port ?? Self.portFromEnvironment
        self.staleTimeout = staleTimeout
        self.commandTimeout = commandTimeout
        self.retryInterval = retryInterval
        self.identifyTimeout = identifyTimeout
    }

    // MARK: private state

    private final class Conn: @unchecked Sendable {
        let id: Int
        let nw: NWConnection
        var browser: String?
        var identified = false
        init(id: Int, nw: NWConnection) { self.id = id; self.nw = nw }
    }

    private var listener: NWListener?
    private var conns: [Int: Conn] = [:]
    private var nextConnId = 1
    private var states: [String: MeetingCall] = [:]
    private var tabConn: [String: Int] = [:]
    private var pending: [String: (conn: Int, cont: CheckedContinuation<String?, Never>)] = [:]
    /// One-shot timer for the next state expiry (only armed while some tab state exists).
    private var pruneTimer: Timer?
    private var pruneAt: Date?
    private static let debug = ProcessInfo.processInfo.environment["CUTPAD_DEBUG"] != nil
    private var retryWork: DispatchWorkItem?
    private var running = false

    // MARK: lifecycle

    public func start() {
        guard !running else { return }
        running = true
        listen()
    }

    public func stop() {
        guard running else { return }
        running = false
        retryWork?.cancel(); retryWork = nil
        pruneTimer?.invalidate(); pruneTimer = nil; pruneAt = nil
        listener?.cancel(); listener = nil
        for c in conns.values { c.nw.cancel() }
        for id in Array(conns.keys) { dropConn(id, reason: nil) }
        states = [:]; tabConn = [:]
        listening = false
        recompute()
    }

    private func log(_ s: String) {
        onLog?(s)
        if Self.debug {
            try? FileHandle.standardError.write(contentsOf: Data("[bridge] \(s)\n".utf8))
        }
    }

    private func listen() {
        guard running, listener == nil else { return }
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = Self.maxMessageSize
        ws.setClientRequestHandler(.main) { [weak self] _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value ?? ""
            let ok = origin.hasPrefix("chrome-extension://")
            if !ok {
                let o = origin.isEmpty ? "(none)" : origin
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.log("rejected connection from origin \(o)") } }
            }
            return NWProtocolWebSocket.Response(status: ok ? .accept : .reject, subprotocol: nil)
        }
        let params = NWParameters.tcp
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        params.acceptLocalOnly = true
        params.allowLocalEndpointReuse = false
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { fail("Bad bridge port \(port)"); return }
        params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        let l: NWListener
        do {
            l = try NWListener(using: params)
        } catch {
            fail("Can't listen on port \(port): \(error.localizedDescription)")
            return
        }
        listener = l
        l.newConnectionHandler = { [weak self] nw in
            MainActor.assumeIsolated { self?.accept(nw) }
        }
        l.stateUpdateHandler = { [weak self, weak l] st in
            MainActor.assumeIsolated {
                guard let self, let l, self.listener === l else { return }
                switch st {
                case .ready:
                    self.listening = true
                    self.lastError = nil
                    self.log("listening on 127.0.0.1:\(self.port)")
                case .failed(let e), .waiting(let e):
                    l.cancel()
                    self.listener = nil
                    self.listening = false
                    if case .posix(let code) = e, code == .EADDRINUSE {
                        self.fail("Port \(self.port) is in use (another CutPad running?)")
                    } else {
                        self.fail("Bridge listener: \(e.localizedDescription)")
                    }
                default: break
                }
            }
        }
        l.start(queue: .main)
    }

    private func fail(_ msg: String) {
        lastError = msg
        log("\(msg); retrying in \(retryInterval.formatted()) s")
        retryWork?.cancel()
        let w = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.listen() } }
        retryWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + retryInterval, execute: w)
    }

    // MARK: connections

    private func accept(_ nw: NWConnection) {
        guard conns.count < Self.maxConnections else {
            nw.cancel()
            log("rejected connection: already \(conns.count) open")
            return
        }
        let c = Conn(id: nextConnId, nw: nw)
        nextConnId += 1
        conns[c.id] = c
        nw.stateUpdateHandler = { [weak self] st in
            MainActor.assumeIsolated {
                guard let self else { return }
                switch st {
                case .failed, .cancelled:
                    self.dropConn(c.id, reason: "closed")
                default: break
                }
            }
        }
        nw.start(queue: .main)
        receive(c)
        DispatchQueue.main.asyncAfter(deadline: .now() + identifyTimeout) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let c = self.conns[c.id], !c.identified else { return }
                self.dropConn(c.id, reason: "closed (no hello; rejected or not an extension)")
            }
        }
    }

    private func dropConn(_ id: Int, reason: String?) {
        guard let c = conns.removeValue(forKey: id) else { return }
        c.nw.cancel()
        for (pid, p) in pending where p.conn == id { finish(pid, "extension disconnected") }
        for (tab, cid) in tabConn where cid == id {
            tabConn[tab] = nil
            states[tab] = nil
        }
        clients.removeAll { $0.id == id }
        if let reason { log("client \(id) \(reason)") }
        recompute()
    }

    private func receive(_ c: Conn) {
        c.nw.receiveMessage { [weak self] data, ctx, _, err in
            MainActor.assumeIsolated {
                guard let self, self.conns[c.id] != nil else { return }
                if err != nil { self.dropConn(c.id, reason: "error"); return }
                let md = ctx?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
                if md?.opcode == .close { self.dropConn(c.id, reason: "closed"); return }
                if let data, !data.isEmpty { self.handle(data, from: c) }
                if self.conns[c.id] != nil { self.receive(c) }
            }
        }
    }

    private func sendJSON(_ obj: [String: Any], to c: Conn) {
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        let md = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "text", metadata: [md])
        c.nw.send(content: data, contentContext: ctx, isComplete: true, completion: .idempotent)
    }

    // MARK: messages

    private func handle(_ data: Data, from c: Conn) {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = o["type"] as? String else { return }
        if !c.identified {
            // Only accepted (Origin-checked) WebSocket connections can deliver messages.
            c.identified = true
            clients.append(BridgeClient(id: c.id, browser: nil, connectedAt: Date()))
            log("client \(c.id) connected")
        }
        switch type {
        case "hello":
            let b = (o["browser"] as? String).flatMap { $0.isEmpty ? nil : String($0.prefix(40)) }
            c.browser = b
            if let i = clients.firstIndex(where: { $0.id == c.id }) { clients[i].browser = b }
            log("client \(c.id) hello: \(b ?? "?") v\(o["version"].map { "\($0)" } ?? "?")")
        case "state":
            guard let tab = o["tab"] as? String, !tab.isEmpty, tab.utf8.count <= 200 else { return }
            if tabConn[tab] != c.id,
               tabConn.values.lazy.filter({ $0 == c.id }).count >= Self.maxTabsPerConnection {
                log("client \(c.id): ignoring state for \(tab) (over \(Self.maxTabsPerConnection) tabs)")
                return
            }
            let prefix = tab.split(separator: ":", maxSplits: 1).first.map(String.init) ?? ""
            let call = MeetingCall(
                tab: tab,
                site: String((o["site"] as? String ?? "").prefix(40)),
                inCall: o["inCall"] as? Bool ?? false,
                mic: Self.norm(o["mic"], ["on", "off"]),
                cam: Self.norm(o["cam"], ["on", "off"]),
                hand: Self.norm(o["hand"], ["up", "down"]),
                title: String((o["title"] as? String ?? "").prefix(120)),
                visible: o["visible"] as? Bool ?? false,
                browser: c.browser ?? prefix,
                updated: Date())
            states[tab] = call
            tabConn[tab] = c.id
            recompute()
        case "gone":
            guard let tab = o["tab"] as? String else { return }
            states[tab] = nil
            tabConn[tab] = nil
            recompute()
        case "result":
            guard let id = o["id"] as? String else { return }
            let ok = o["ok"] as? Bool ?? false
            finish(id, ok ? nil : ((o["error"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "command failed"))
        case "ping":
            sendJSON(["type": "pong"], to: c)
        default:
            break
        }
    }

    private static func norm(_ v: Any?, _ allowed: [String]) -> String {
        guard let s = (v as? String)?.lowercased(), allowed.contains(s) else { return "unknown" }
        return s
    }

    private func recompute() {
        let now = Date()
        for (tab, s) in states where now.timeIntervalSince(s.updated) > staleTimeout {
            states[tab] = nil
            tabConn[tab] = nil
            log("state for \(tab) went stale")
        }
        let active = states.values.filter(\.inCall).max { $0.updated < $1.updated }
        // `updated` alone changes with every 5 s state heartbeat; don't republish for that
        // (it would re-render every observer and re-push binds for nothing).
        if !Self.sameCall(active, activeCall) { activeCall = active }
        scheduleExpiry()
    }

    private static func sameCall(_ a: MeetingCall?, _ b: MeetingCall?) -> Bool {
        guard var a, let b else { return a == nil && b == nil }
        a.updated = b.updated
        return a == b
    }

    /// Arms a single timer for when the oldest tab state goes stale (instead of polling).
    private func scheduleExpiry() {
        guard running, let oldest = states.values.map(\.updated).min() else {
            pruneTimer?.invalidate(); pruneTimer = nil; pruneAt = nil
            return
        }
        let due = oldest.addingTimeInterval(staleTimeout + 0.05)
        if let at = pruneAt, pruneTimer != nil, at == due { return }
        pruneTimer?.invalidate()
        let t = Timer(fire: max(due, Date()), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { guard let self else { return }; self.pruneTimer = nil; self.pruneAt = nil; self.recompute() }
        }
        t.tolerance = min(1, staleTimeout / 10)
        RunLoop.main.add(t, forMode: .common)
        pruneTimer = t
        pruneAt = due
    }

    // MARK: commands

    /// Sends a command to the tab's extension and waits for its `result`.
    /// Returns nil on success, else a short error (timeout after `commandTimeout`).
    public func send(command: String, tab: String) async -> String? {
        guard let cid = tabConn[tab], let c = conns[cid] else { return "extension not connected" }
        let id = UUID().uuidString
        let timeout = commandTimeout
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            pending[id] = (cid, cont)
            sendJSON(["type": "command", "id": id, "tab": tab, "action": command], to: c)
            log("command \(command) → \(tab)")
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
                MainActor.assumeIsolated { self?.finish(id, "no reply from browser") }
            }
        }
    }

    /// Sends `command` to the active call, applying an optimistic state change right away
    /// (mic/cam/hand toggles), which the next `state` message corrects. Returns
    /// `MeetingBridge.noCallError` when there is no active call.
    public func sendToActiveCall(_ command: String) async -> String? {
        guard let call = activeCall else { return Self.noCallError }
        let before = states[call.tab]
        if var s = before {
            switch command {
            case "mic_toggle": if let on = s.micOn { s.mic = on ? "off" : "on" }
            case "mic_mute": s.mic = "off"
            case "mic_unmute": s.mic = "on"
            case "cam_toggle": if let on = s.camOn { s.cam = on ? "off" : "on" }
            case "hand_toggle": if let up = s.handUp { s.hand = up ? "down" : "up" }
            default: break
            }
            if s != before { states[call.tab] = s; recompute() }
        }
        let err = await send(command: command, tab: call.tab)
        // Undo the optimistic change if the command failed and no fresh state arrived since.
        if err != nil, let before, let now = states[call.tab], now.updated == before.updated, now != before {
            states[call.tab] = before
            recompute()
        }
        return err
    }

    private func finish(_ id: String, _ err: String?) {
        guard let p = pending.removeValue(forKey: id) else { return }
        p.cont.resume(returning: err)
    }
}
