import Foundation
import Network

/// The private line between the Claude connector (the `cuescreens-mcp` helper,
/// started by the Claude app) and this app. It listens on 127.0.0.1 only, on
/// a port the system picks, and answers only callers holding the token in
/// ~/Library/Application Support/CueScreens/bridge.json (owner only).
///
/// One JSON object per line each way:
///   {"token": "...", "op": "list"}                         -> {"tools": [...], "instructions": "..."}
///   {"token": "...", "op": "call", "name": "...", "input": {...}} -> {"text": "...", "isError": false}
@MainActor
final class MCPBridge {
    static let shared = MCPBridge()

    private var listener: NWListener?
    private let token = MCPBridge.randomToken()
    private(set) var port: UInt16 = 0

    static var infoFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CueScreens/bridge.json")
    }

    func start() {
        guard listener == nil else { return }
        // A headless tool test is a second copy of the app: it must not take the connector (and every script
        // reading bridge.json) away from the copy the operator is running (it did, mid test).
        // Every headless test copy, not only the tool test: the bugfix test wrote bridge.json over the running
        // app's and removed it on exit (scripts lost the connector until a relaunch).
        let env = ProcessInfo.processInfo.environment
        guard ["CUESCREENS_TOOLTEST", "CUESCREENS_BUGFIXTEST", "CUESCREENS_VIEWTEST", "CUESCREENS_SNAPSHOT"]
                .allSatisfy({ env[$0] == nil }) else { return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        params.acceptLocalOnly = true
        guard let l = try? NWListener(using: params) else { Live.shared.log("Claude connector: could not open its local port"); return }
        l.stateUpdateHandler = { state in
            Task { @MainActor in
                if case .ready = state, let p = l.port?.rawValue {
                    MCPBridge.shared.port = p
                    MCPBridge.shared.writeInfo()
                }
            }
        }
        l.newConnectionHandler = { c in
            Task { @MainActor in MCPBridge.shared.accept(c) }
        }
        l.start(queue: .main)
        listener = l
    }

    func stop() {
        guard listener != nil else { return }      // a test copy never wrote the file: leave the running app's alone
        listener?.cancel()
        listener = nil
        // Only this copy's file: a newer copy may already have written its own.
        if let data = try? Data(contentsOf: Self.infoFile),
           let info = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           info["pid"] as? Int == Int(ProcessInfo.processInfo.processIdentifier) {
            try? FileManager.default.removeItem(at: Self.infoFile)
        }
    }

    private func writeInfo() {
        let dir = Self.infoFile.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let info = ["port": Int(port), "token": token, "pid": Int(ProcessInfo.processInfo.processIdentifier)] as [String: Any]
        guard let data = try? JSONSerialization.data(withJSONObject: info) else { return }
        // Created owner only, then written, so the token is never readable by others.
        FileManager.default.createFile(atPath: Self.infoFile.path, contents: nil, attributes: [.posixPermissions: 0o600])
        try? data.write(to: Self.infoFile)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: Self.infoFile.path)
    }

    // MARK: Connections

    private func accept(_ c: NWConnection) {
        c.start(queue: .main)
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
            Task { @MainActor in
                var buf = buffer
                if let data { buf.append(data) }
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]
                    buf = Data(buf[buf.index(after: nl)...])
                    await self.handle(Data(line), on: c)
                }
                // A request can carry a whole manuscript, so the limit is generous; it only stops a line that never ends.
                if buf.count > 64 << 20 { c.cancel(); return }
                if done || error != nil { c.cancel() } else { self.receive(c, buffer: buf) }
            }
        }
    }

    private func handle(_ line: Data, on c: NWConnection) async {
        var reply: [String: Any]
        if let req = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
           let t = req["token"] as? String, t == token {
            switch req["op"] as? String {
            case "list":
                reply = ["tools": Self.mcpTools(), "instructions": Connector.instructions]
            case "call":
                let name = req["name"] as? String ?? ""
                let input = req["input"] as? [String: Any] ?? [:]
                if name != "get_show" { Live.shared.log("Claude: \(name)") }   // reads would bury what happened
                let outcome = await AssistantTools.run(name, input) { q in await Connector.shared.confirm(q) }
                if let s = outcome.summary { Live.shared.log("Claude app: \(s)") }
                reply = ["text": outcome.text, "isError": outcome.isError]
            default:
                reply = ["error": "unknown op"]
            }
        } else {
            reply = ["error": "not authorized"]
        }
        var out = (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8)
        out.append(0x0A)
        c.send(content: out, completion: .contentProcessed { _ in })
    }

    /// The assistant's tools in MCP's shape.
    static func mcpTools() -> [[String: Any]] {
        AssistantTools.listed.map { d in
            ["name": d["name"] ?? "", "description": d["description"] ?? "", "inputSchema": d["input_schema"] ?? ["type": "object"]]
        }
    }

    private static func randomToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
