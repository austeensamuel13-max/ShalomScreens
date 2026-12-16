import Foundation
import Network
import Observation

/// Merlin's line into the app, alongside Claude's (MCPBridge). Claude works
/// from this Mac through the local connector; Merlin (Muse) works from
/// another computer over Tailscale, so this listener is stricter:
///
/// - Off until the operator turns it on in Setup > Network (port 57135).
/// - A pairing token generated on this Mac, kept in the Keychain, never in
///   the library or show.json. Regenerating it in Setup invalidates the old.
/// - Remote peers must also pass NetAccess ("Accept control from other
///   computers") AND be listed by address: unlike the other services, a
///   blank allowed-address list refuses remote Merlin connections, because
///   this line carries the full assistant tools, not just slide commands.
///
/// Same JSON-lines protocol as MCPBridge, dispatching to the same
/// AssistantTools, so Merlin gets exactly the tools Claude gets:
///   {"token": "...", "op": "list"}                          -> {"tools": [...], "instructions": "..."}
///   {"token": "...", "op": "call", "name": "...", "input": {...}} -> {"text": "...", "isError": false}
///
/// One-click pairing ("Add to Merlin" in Setup, like Add to Claude): the
/// button opens a five-minute window. Inside it only, an unauthenticated
/// {"type": "pair", "name": "Merlin"} from a Tailscale-range (100.64.0.0/10)
/// or loopback peer asks the operator on this Mac to Accept or Decline,
/// naming the peer address. Accept rotates the token, lists the peer in
/// Allowed addresses, and returns the token on that connection. Outside the
/// window a pair request is refused like any unauthenticated request, and
/// one attempt (accepted, declined, or timed out) closes the window. The
/// manual token/allowlist route in Setup keeps working as the fallback.
@MainActor
@Observable
final class MerlinBridge {
    static let shared = MerlinBridge()

    /// "Off", "Listening on 57135", or the problem, for Setup's Network page.
    private(set) var status = "Off"
    /// The last tool Merlin called, for Setup.
    private(set) var lastTool: String?
    /// Seconds left in the Add to Merlin pairing window, nil when closed.
    private(set) var pairingSecondsLeft: Int?
    /// The pairing outcome in plain words ("Merlin paired from 100.x…"),
    /// for Setup. Never contains the token.
    private(set) var pairingMessage: String?

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var listeningPort = 0
    @ObservationIgnored private var connections: [ObjectIdentifier: NWConnection] = [:]
    /// Connections let in only to pair (not yet listed/authenticated): they
    /// may send one pair request and nothing else.
    @ObservationIgnored private var pairingOnly: Set<ObjectIdentifier> = []
    @ObservationIgnored private var pairingDeadline: Date?
    @ObservationIgnored private var pairingTimer: Task<Void, Never>?
    /// A pair alert is on screen; a second pair request is refused meanwhile.
    @ObservationIgnored private var pairingAsking = false

    /// How long Add to Merlin waits for Merlin to knock.
    static let pairingWindowSeconds = 300
    // The access settings as last applied, so open connections can be
    // re-judged when the operator narrows them.
    @ObservationIgnored private var allowRemote = false
    @ObservationIgnored private var allowedHosts: [String] = []

    /// One request line may carry a whole manuscript; the cap only stops a
    /// line that never ends (MCPBridge, local only, allows more).
    static let maxMessageBytes = 16 << 20

    // MARK: Pairing token

    /// The token Merlin must present, generated on this Mac and kept in the
    /// Keychain. Created the first time Setup shows it or the bridge starts.
    static func pairingToken() -> String {
        if let t = Keychain.get(Keychain.merlin), !t.isEmpty { return t }
        let t = randomToken()
        Keychain.set(Keychain.merlin, t)
        return t
    }

    /// A fresh token; the old one stops working at once, open lines included.
    @discardableResult
    func regenerateToken() -> String {
        rotateToken(except: nil)
    }

    /// Rotates the token, closing every open line but `keep` (the pairing
    /// connection the new token is about to be returned on).
    @discardableResult
    private func rotateToken(except keep: NWConnection?) -> String {
        let t = Self.randomToken()
        Keychain.set(Keychain.merlin, t)
        for c in connections.values where c !== keep { c.cancel() }
        connections = connections.filter { $0.value === keep }
        pairingOnly = pairingOnly.filter { connections[$0] != nil }
        Live.shared.log("Merlin: pairing token regenerated")
        return t
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Compares without stopping at the first difference, so the time taken
    /// says nothing about how much of a guessed token was right.
    static func tokenMatches(_ given: String, _ expected: String) -> Bool {
        let a = Array(given.utf8), b = Array(expected.utf8)
        guard !b.isEmpty else { return false }
        var diff = a.count ^ b.count
        for i in 0..<max(a.count, b.count) {
            diff |= Int(a.indices.contains(i) ? a[i] : 0) ^ Int(b.indices.contains(i) ? b[i] : 0)
        }
        return diff == 0
    }

    // MARK: Who may connect

    /// Pure rule, self-tested: this Mac always; another computer only when
    /// remote control is on AND its address is listed (blank list refuses).
    static func peerAllowed(host: String, isLocal: Bool, allowRemote: Bool, allowedHosts: [String]) -> Bool {
        if isLocal { return true }
        guard allowRemote else { return false }
        let listed = Set(allowedHosts.map(NetAccess.normal).filter { !$0.isEmpty })
        return !listed.isEmpty && listed.contains(NetAccess.normal(host))
    }

    private func peerAllowed(_ c: NWConnection) -> Bool {
        guard case .hostPort(let host, _) = c.endpoint else { return false }
        let h = "\(host)"
        let isLocal = NetAccess.isLoopback(h) || NetAccess.isThisMac(h)
        return NetAccess.allows(c.endpoint)
            && Self.peerAllowed(host: h, isLocal: isLocal, allowRemote: allowRemote, allowedHosts: allowedHosts)
    }

    /// The peer's address as Setup shows it, or nil for a non-address endpoint.
    private func peerHost(_ c: NWConnection) -> String? {
        guard case .hostPort(let host, _) = c.endpoint else { return nil }
        return NetAccess.normal("\(host)")
    }

    // MARK: One-click pairing rules (pure, self-tested)

    /// Tailscale hands out 100.64.0.0/10 (100.64.x.x–100.127.x.x), plus the
    /// fd7a:115c:a1e0::/48 IPv6 range. Only such peers (or loopback) may even
    /// ask to pair; a LAN or internet address never reaches the alert.
    static func isTailnetAddress(_ raw: String) -> Bool {
        let h = NetAccess.normal(raw)
        if h.hasPrefix("fd7a:115c:a1e0:") || h == "fd7a:115c:a1e0::1" { return true }
        let parts = h.split(separator: ".")
        guard parts.count == 4, let a = Int(parts[0]), let b = Int(parts[1]),
              parts.allSatisfy({ Int($0) != nil && (0...255).contains(Int($0)!) }) else { return false }
        return a == 100 && (64...127).contains(b)
    }

    /// Who may knock during the pairing window: window open AND (loopback or
    /// tailnet). Outside the window nobody pairs, whatever the address.
    static func pairingPeerAllowed(host: String, windowOpen: Bool) -> Bool {
        windowOpen && (NetAccess.isLoopback(host) || isTailnetAddress(host))
    }

    /// The allowed-address list after a successful pairing: Merlin's address
    /// appended, existing entries kept (never silently wiped), no duplicate,
    /// and loopback never added (this Mac is always allowed anyway).
    static func allowedHostsAfterPairing(_ existing: [String], peer: String) -> [String] {
        let p = NetAccess.normal(peer)
        guard !p.isEmpty, !NetAccess.isLoopback(p) else { return existing }
        guard !existing.map(NetAccess.normal).contains(p) else { return existing }
        return existing + [p]
    }

    // MARK: The pairing window (Add to Merlin)

    var pairingWindowOpen: Bool {
        guard let pairingDeadline else { return false }
        return Date() < pairingDeadline
    }

    /// Opens the window. Setup's Add to Merlin button first turns on remote
    /// control and this bridge; the countdown shows in Setup until Merlin
    /// pairs, the operator cancels, or five minutes pass.
    func beginPairing() {
        pairingMessage = nil
        pairingDeadline = Date().addingTimeInterval(TimeInterval(Self.pairingWindowSeconds))
        pairingSecondsLeft = Self.pairingWindowSeconds
        setStatus("Waiting for Merlin to pair…")
        Live.shared.log("Merlin: pairing window open for \(Self.pairingWindowSeconds / 60) minutes")
        pairingTimer?.cancel()
        pairingTimer = Task { @MainActor [weak self] in
            while let self, let deadline = self.pairingDeadline {
                let left = Int(deadline.timeIntervalSinceNow.rounded())
                if left <= 0 { self.closePairingWindow(message: "Pairing timed out. Click Add to Merlin to try again."); return }
                self.pairingSecondsLeft = left
                try? await Task.sleep(nanoseconds: 500_000_000)
                if Task.isCancelled { return }
            }
        }
    }

    /// Cancel from Setup. A pair alert already on screen still resolves, but
    /// Accept after the window closes is refused as timed out.
    func cancelPairing() {
        closePairingWindow(message: "Pairing cancelled.")
    }

    private func closePairingWindow(message: String?) {
        guard pairingDeadline != nil else { return }
        pairingDeadline = nil
        pairingSecondsLeft = nil
        pairingTimer?.cancel()
        pairingTimer = nil
        if let message { pairingMessage = message }
        // Pairing-only lines have nothing left to say, unless an alert is up:
        // that line still needs its answer (declined / timed out) delivered.
        if !pairingAsking {
            for id in pairingOnly { connections[id]?.cancel(); connections.removeValue(forKey: id) }
            pairingOnly = []
        }
        if listener != nil { setStatus(listeningStatus(listeningPort)) }
    }

    // MARK: Start and stop, from the control settings

    /// Called whenever the control settings are applied or edited. Cheap to
    /// call often: the listener restarts only when on/off or the port changes.
    func apply(_ c: ControlSettings) {
        allowRemote = c.allowRemoteControl
        allowedHosts = c.allowedHosts
        // Narrowing who may connect ends sessions that are already open.
        // Pairing-only lines are exempt while the window is open: they are
        // not listed yet, that is the point of pairing.
        for conn in Array(connections.values)
        where !peerAllowed(conn) && !(pairingWindowOpen && pairingOnly.contains(ObjectIdentifier(conn))) {
            Live.shared.log("Merlin: closed a connection the access settings no longer allow")
            conn.cancel()
            connections.removeValue(forKey: ObjectIdentifier(conn))
        }
        guard c.merlinEnabled else { stop(); return }
        // Headless test copies never take the operator's ports (as MCPBridge).
        let env = ProcessInfo.processInfo.environment
        guard ["CUESCREENS_TOOLTEST", "CUESCREENS_BUGFIXTEST", "CUESCREENS_VIEWTEST", "CUESCREENS_SNAPSHOT", "CUESCREENS_MERLINTEST"]
                .allSatisfy({ env[$0] == nil }) else { return }
        _ = Self.pairingToken()   // so Setup can show it and Merlin can pair
        if listener != nil, listeningPort == c.merlinPort {
            if !pairingWindowOpen { setStatus(listeningStatus(c.merlinPort)) }
            return
        }
        start(port: c.merlinPort)
    }

    func stop() {
        pairingDeadline = nil
        pairingSecondsLeft = nil
        pairingTimer?.cancel()
        pairingTimer = nil
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        listeningPort = 0
        for c in connections.values { c.cancel() }
        connections = [:]
        pairingOnly = []
        setStatus("Off")
    }

    private func listeningStatus(_ port: Int) -> String {
        if allowRemote, allowedHosts.map(NetAccess.normal).filter({ !$0.isEmpty }).isEmpty {
            return "Listening on \(port), but remote Merlin is refused until an allowed address is listed"
        }
        if !allowRemote {
            return "Listening on \(port), this Mac only until \"Accept control from other computers\" is on"
        }
        return "Listening on \(port)"
    }

    private func start(port: Int) {
        stop()
        guard (1...65535).contains(port), let p = NWEndpoint.Port(rawValue: UInt16(port)) else {
            setStatus("Port \(port) is not valid")
            return
        }
        let params = NWParameters.tcp
        params.allowLocalEndpointReuse = true
        let l: NWListener
        do {
            l = try NWListener(using: params, on: p)
        } catch {
            setStatus("Could not listen on \(port): \(error.localizedDescription)")
            Live.shared.log("Merlin: could not listen on port \(port)")
            return
        }
        l.stateUpdateHandler = { [weak self, weak l] state in
            Task { @MainActor in
                guard let self, let l, self.listener === l else { return }
                switch state {
                case .ready:
                    if !self.pairingWindowOpen { self.setStatus(self.listeningStatus(port)) }
                    Live.shared.log("Merlin: listening on port \(port)")
                case .failed(let err):
                    self.setStatus("Could not listen on \(port): \(err.localizedDescription)")
                case .waiting(let err):
                    self.setStatus("Waiting for the network: \(err.localizedDescription)")
                default:
                    break
                }
            }
        }
        l.newConnectionHandler = { [weak self] c in
            Task { @MainActor in self?.accept(c) }
        }
        l.start(queue: .main)
        listener = l
        listeningPort = port
        setStatus("Starting on \(port)")
    }

    private func setStatus(_ s: String) {
        status = s
        ControlServices.shared.setStatus("Merlin", s)
    }

    // MARK: Connections

    private func accept(_ c: NWConnection) {
        // Judged before a byte is read, like every other network service,
        // plus Merlin's stricter listed-address rule. The one exception is
        // the pairing window: a tailnet/loopback peer may connect to ask,
        // and that line can do nothing but pair (see handle).
        if !peerAllowed(c) {
            guard let host = peerHost(c),
                  Self.pairingPeerAllowed(host: host, windowOpen: pairingWindowOpen) else {
                Live.shared.log("Merlin: refused a connection that is not a listed address")
                c.cancel()
                return
            }
            pairingOnly.insert(ObjectIdentifier(c))
            Live.shared.log("Merlin: pairing request connection from \(host)")
        }
        connections[ObjectIdentifier(c)] = c
        c.stateUpdateHandler = { [weak self] state in
            if case .failed = state { Task { @MainActor in self?.forget(c) } }
            if case .cancelled = state { Task { @MainActor in self?.forget(c) } }
        }
        c.start(queue: .main)
        receive(c, buffer: Data())
    }

    private func forget(_ c: NWConnection) {
        c.stateUpdateHandler = nil   // the handler captures the connection
        connections.removeValue(forKey: ObjectIdentifier(c))
        pairingOnly.remove(ObjectIdentifier(c))
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            Task { @MainActor in
                var buf = buffer
                if let data { buf.append(data) }
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]
                    buf = Data(buf[buf.index(after: nl)...])
                    if line.count > Self.maxMessageBytes { c.cancel(); self.forget(c); return }
                    await self.handle(Data(line), on: c)
                }
                if buf.count > Self.maxMessageBytes { c.cancel(); self.forget(c); return }
                if done || error != nil { c.cancel(); self.forget(c) } else { self.receive(c, buffer: buf) }
            }
        }
    }

    private func handle(_ line: Data, on c: NWConnection) async {
        let req = try? JSONSerialization.jsonObject(with: line) as? [String: Any]
        // Pairing is the only unauthenticated request, and only in-window.
        if let req, (req["type"] as? String) == "pair" || (req["op"] as? String) == "pair" {
            await handlePair(req, on: c)
            return
        }
        if pairingOnly.contains(ObjectIdentifier(c)) {
            // Let in to pair, tried something else: refused and closed.
            Live.shared.log("Merlin: refused a non-pairing request on a pairing connection")
            send(["error": "not authorized"], on: c, closeAfter: true)
            return
        }
        var reply: [String: Any]
        // Read fresh each request, so regenerating in Setup takes effect at once.
        let expected = Keychain.get(Keychain.merlin) ?? ""
        if let req,
           let t = req["token"] as? String, Self.tokenMatches(t, expected) {
            switch req["op"] as? String {
            case "list":
                reply = ["tools": MCPBridge.mcpTools(), "instructions": Self.instructions]
            case "call":
                let name = req["name"] as? String ?? ""
                let input = req["input"] as? [String: Any] ?? [:]
                if name != "get_show" { Live.shared.log("Merlin: \(name)") }   // reads would bury what happened
                lastTool = name
                let outcome = await AssistantTools.run(name, input) { q in
                    await Connector.shared.confirm(Self.merlinQuestion(q), asker: "Merlin")
                }
                if let s = outcome.summary { Live.shared.log("Merlin: \(s)") }
                ControlServices.shared.note(name, source: "Merlin", ok: !outcome.isError)
                reply = ["text": outcome.text, "isError": outcome.isError]
            default:
                reply = ["error": "unknown op"]
            }
        } else {
            Live.shared.log("Merlin: refused a request with a wrong pairing token")
            reply = ["error": "not authorized"]
        }
        send(reply, on: c)
    }

    private func send(_ reply: [String: Any], on c: NWConnection, closeAfter: Bool = false) {
        var out = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
        out.append(0x0A)
        c.send(content: out, completion: .contentProcessed { [weak self] _ in
            guard closeAfter else { return }
            Task { @MainActor in
                c.cancel()
                self?.forget(c)
            }
        })
    }

    /// One pairing attempt: alert the operator, and on Accept hand Merlin a
    /// fresh token and list its address. The window closes whatever happens.
    private func handlePair(_ req: [String: Any], on c: NWConnection) async {
        let host = peerHost(c) ?? ""
        guard Self.pairingPeerAllowed(host: host, windowOpen: pairingWindowOpen), !pairingAsking else {
            Live.shared.log("Merlin: refused a pairing request outside the pairing window")
            send(["error": "pairing not open"], on: c, closeAfter: pairingOnly.contains(ObjectIdentifier(c)))
            return
        }
        pairingAsking = true
        // The request's self-chosen name is not trusted in the alert.
        let accepted = await Connector.shared.confirm(
            "Merlin at \(host) wants to connect to Shalom Screens with the same assistant tools Claude has. "
                + "Accepting lists \(host) in Allowed addresses and gives Merlin a fresh pairing token.",
            asker: "Merlin", title: "Merlin is asking to connect",
            allowLabel: "Accept", declineLabel: "Decline")
        pairingAsking = false
        guard accepted else {
            Live.shared.log("Merlin: pairing from \(host) declined on this Mac")
            pairingOnly.remove(ObjectIdentifier(c))   // so closing the window doesn't cut the reply
            closePairingWindow(message: "Pairing declined.")
            send(["error": "pairing declined"], on: c, closeAfter: true)
            return
        }
        guard pairingWindowOpen else {
            Live.shared.log("Merlin: pairing from \(host) accepted after the window closed; refused")
            pairingOnly.remove(ObjectIdentifier(c))
            closePairingWindow(message: "Pairing timed out. Click Add to Merlin to try again.")
            send(["error": "pairing timed out"], on: c, closeAfter: true)
            return
        }
        // List the peer (appended, existing entries kept), make sure the
        // doors this pairing needs stay on, and persist through the store.
        Store.shared.editShow { show in
            show.control.allowRemoteControl = true
            show.control.merlinEnabled = true
            show.control.allowedHosts = Self.allowedHostsAfterPairing(show.control.allowedHosts, peer: host)
        }
        pairingOnly.remove(ObjectIdentifier(c))   // a normal line from here on
        let token = rotateToken(except: c)
        closePairingWindow(message: "Merlin paired from \(host).")
        ControlServices.shared.settingsChanged()
        Live.shared.log("Merlin: paired from \(host); address listed, token rotated")
        // The token travels only on this connection; it is never logged.
        send(["type": "paired", "token": token, "port": listeningPort], on: c)
    }

    /// The tools' confirmation questions name Claude (they were written for
    /// the connector); Merlin's alerts name Merlin. Claude's path is untouched.
    static func merlinQuestion(_ q: String) -> String {
        q.replacingOccurrences(of: "Claude", with: "Merlin")
    }

    /// What Merlin reads when it connects: Claude's instructions, with the
    /// app's fork name. Connector.instructions itself is unchanged.
    static var instructions: String {
        "You are Merlin, working in Shalom Screens alongside Claude, who may also be connected. "
            + Connector.instructions.replacingOccurrences(of: "Churchfront Screens", with: "Shalom Screens")
    }
}
