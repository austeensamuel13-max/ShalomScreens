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
@MainActor
@Observable
final class MerlinBridge {
    static let shared = MerlinBridge()

    /// "Off", "Listening on 57135", or the problem, for Setup's Network page.
    private(set) var status = "Off"
    /// The last tool Merlin called, for Setup.
    private(set) var lastTool: String?

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var listeningPort = 0
    @ObservationIgnored private var connections: [ObjectIdentifier: NWConnection] = [:]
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
        let t = Self.randomToken()
        Keychain.set(Keychain.merlin, t)
        for c in connections.values { c.cancel() }
        connections = [:]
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

    // MARK: Start and stop, from the control settings

    /// Called whenever the control settings are applied or edited. Cheap to
    /// call often: the listener restarts only when on/off or the port changes.
    func apply(_ c: ControlSettings) {
        allowRemote = c.allowRemoteControl
        allowedHosts = c.allowedHosts
        // Narrowing who may connect ends sessions that are already open.
        for conn in Array(connections.values) where !peerAllowed(conn) {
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
            setStatus(listeningStatus(c.merlinPort))
            return
        }
        start(port: c.merlinPort)
    }

    func stop() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        listeningPort = 0
        for c in connections.values { c.cancel() }
        connections = [:]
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
                    self.setStatus(self.listeningStatus(port))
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
        // plus Merlin's stricter listed-address rule.
        guard peerAllowed(c) else {
            Live.shared.log("Merlin: refused a connection that is not a listed address")
            c.cancel()
            return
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
        var reply: [String: Any]
        // Read fresh each request, so regenerating in Setup takes effect at once.
        let expected = Keychain.get(Keychain.merlin) ?? ""
        if let req = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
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
        var out = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
        out.append(0x0A)
        c.send(content: out, completion: .contentProcessed { _ in })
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
