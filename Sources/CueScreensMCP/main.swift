// cuescreens-mcp: the Claude connector for Churchfront Screens (named "churchfront-screens" in Claude).
//
// The Claude app starts this over stdio (MCP, newline-delimited JSON-RPC 2.0).
// It forwards every tool call to the running CueScreens through the
// local bridge described in ~/Library/Application Support/CueScreens/bridge.json,
// starting the app first if it is not open. It holds no state of its own.
import Foundation
import AppKit

let supportedVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]
let bundleID = "com.churchfront.cuescreens"

func log(_ s: String) { FileHandle.standardError.write(Data("cuescreens-mcp: \(s)\n".utf8)) }

func send(_ obj: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return }
    d.append(0x0A)
    FileHandle.standardOutput.write(d)
}

func reply(_ id: Any, _ result: [String: Any]) { send(["jsonrpc": "2.0", "id": id, "result": result]) }
func fail(_ id: Any, _ code: Int, _ message: String) {
    send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]])
}

// MARK: The bridge

struct Bridge {
    var port: UInt16
    var token: String

    static var infoFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CueScreens/bridge.json")
    }

    static func read() -> Bridge? {
        guard let d = try? Data(contentsOf: infoFile),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let p = o["port"] as? Int, let t = o["token"] as? String else { return nil }
        if let pid = o["pid"] as? Int32, kill(pid, 0) != 0 { return nil }   // left over from a closed app
        return Bridge(port: UInt16(p), token: t)
    }

    /// The bridge, opening CueScreens and waiting for it when needed.
    static func connect() -> Bridge? {
        if let b = read(), b.ping() { return b }
        log("opening Churchfront Screens")
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let cfg = NSWorkspace.OpenConfiguration()
            cfg.activates = false
            let sem = DispatchSemaphore(value: 0)
            NSWorkspace.shared.openApplication(at: url, configuration: cfg) { _, _ in sem.signal() }
            _ = sem.wait(timeout: .now() + 10)
        } else {
            log("Churchfront Screens is not installed")
            return nil
        }
        for _ in 0..<40 {
            if let b = read(), b.ping() { return b }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return nil
    }

    func ping() -> Bool { (try? request(["op": "list"])) != nil }

    /// One request, one reply line, over a fresh loopback connection.
    func request(_ body: [String: Any], timeout: Int = 600) throws -> [String: Any] {
        var msg = body
        msg["token"] = token
        var data = try JSONSerialization.data(withJSONObject: msg)
        data.append(0x0A)

        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: "bridge", code: 1) }
        defer { close(fd) }
        var tv = timeval(tv_sec: timeout, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let ok = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard ok == 0 else { throw NSError(domain: "bridge", code: 2) }
        _ = data.withUnsafeBytes { write(fd, $0.baseAddress, data.count) }

        var out = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while !out.contains(0x0A) {
            let n = Darwin.read(fd, &buf, buf.count)
            if n <= 0 { break }
            out.append(contentsOf: buf[0..<n])
        }
        guard let nl = out.firstIndex(of: 0x0A),
              let obj = try JSONSerialization.jsonObject(with: out[..<nl]) as? [String: Any] else {
            throw NSError(domain: "bridge", code: 3)
        }
        if let e = obj["error"] as? String { throw NSError(domain: "bridge", code: 4, userInfo: [NSLocalizedDescriptionKey: e]) }
        return obj
    }
}

var bridge: Bridge?
func live() -> Bridge? {
    if let b = bridge, b.ping() { return b }
    bridge = Bridge.connect()
    return bridge
}

let unavailable = "Churchfront Screens is not running and could not be opened on this Mac. Open Churchfront Screens, then try again."

// MARK: The loop

while let line = readLine(strippingNewline: true) {
    guard !line.isEmpty, let msg = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { continue }
    let method = msg["method"] as? String ?? ""
    guard let id = msg["id"] else { continue }            // notifications need no reply
    let params = msg["params"] as? [String: Any] ?? [:]

    switch method {
    case "initialize":
        let asked = params["protocolVersion"] as? String ?? supportedVersions[1]
        let version = supportedVersions.contains(asked) ? asked : supportedVersions[1]
        var result: [String: Any] = [
            "protocolVersion": version,
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "churchfront-screens", "version": "0.1.0"],
        ]
        if let b = live(), let list = try? b.request(["op": "list"]), let ins = list["instructions"] as? String {
            result["instructions"] = ins
        }
        reply(id, result)
    case "ping":
        reply(id, [:])
    case "tools/list":
        if let b = live(), let list = try? b.request(["op": "list"]), let tools = list["tools"] as? [[String: Any]] {
            reply(id, ["tools": tools])
        } else {
            reply(id, ["tools": []])
        }
    case "tools/call":
        let name = params["name"] as? String ?? ""
        let args = params["arguments"] as? [String: Any] ?? [:]
        guard let b = live() else {
            reply(id, ["content": [["type": "text", "text": unavailable]], "isError": true]); continue
        }
        do {
            let r = try b.request(["op": "call", "name": name, "input": args])
            reply(id, ["content": [["type": "text", "text": r["text"] as? String ?? ""]], "isError": r["isError"] as? Bool ?? false])
        } catch {
            reply(id, ["content": [["type": "text", "text": "Churchfront Screens did not answer: \(error.localizedDescription)"]], "isError": true])
        }
    case "resources/list": reply(id, ["resources": []])
    case "prompts/list": reply(id, ["prompts": []])
    default:
        fail(id, -32601, "Method not found: \(method)")
    }
}
