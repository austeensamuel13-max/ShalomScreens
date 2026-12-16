import Foundation
import Network

/// Text over TCP and UDP, and OSC over UDP.
enum NetworkControl {
    /// TCP: one command a line, answered "OK" or "ERR unknown command".
    static func makeTCPServer() -> TCPLineServer {
        TCPLineServer(name: "TCP") { line, _ in
            TextCommand.run(line, source: "TCP") ? "OK\r\n" : "ERR unknown command\r\n"
        }
    }

    /// UDP: each datagram may hold several lines.
    static func makeUDPServer() -> UDPServer {
        UDPServer(name: "UDP") { data, _ in
            for line in lines(data) { TextCommand.run(line, source: "UDP") }
        }
    }

    static func makeOSCServer() -> UDPServer {
        UDPServer(name: "OSC") { data, _ in
            for m in OSC.decode(data) { handleOSC(m) }
        }
    }

    nonisolated static func lines(_ data: Data) -> [String] {
        String(decoding: data, as: UTF8.self)
            .split(whereSeparator: { $0 == "\n" || $0 == "\r" || $0 == "\r\n" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: OSC

    /// A mapping on the exact address first, then the address as a text
    /// command: `/look/Worship` is "look Worship", `/slide 3` is "slide 3".
    @MainActor
    static func handleOSC(_ m: OSCMessage) {
        // Button surfaces send 1 on press and 0 on release. Ignore the release.
        let numbers = m.args.compactMap(\.number)
        if !m.args.isEmpty, numbers.count == m.args.count, numbers.allSatisfy({ $0 == 0 }) { return }

        if ControlRouter.handle(.osc(m.address), source: "OSC") { return }
        for command in oscCommands(m) {
            if !CommandParser.parse(command).isEmpty || textMapped(command) {
                TextCommand.run(command, source: "OSC")
                return
            }
        }
        Live.shared.log("OSC: unknown address \(m.address)")
    }

    @MainActor
    private static func textMapped(_ s: String) -> Bool {
        Store.shared.show.mappings.contains { $0.enabled && ControlRouter.matches($0.trigger, .text(s)) }
    }

    /// Text commands to try for an OSC message, best first.
    nonisolated static func oscCommands(_ m: OSCMessage) -> [String] {
        var parts = m.address.split(separator: "/").map {
            String($0).removingPercentEncoding ?? String($0)
        }
        // /cuescreens/, /screen/ or /presenter/ in front of a command is allowed and ignored.
        if let first = parts.first?.lowercased(), ["cuescreens", "cuescreen", "screen", "presenter"].contains(first) {
            parts.removeFirst()
        }
        guard !parts.isEmpty else { return [] }
        let base = parts.joined(separator: " ")
        let args = m.args.map(\.text).filter { !$0.isEmpty }.joined(separator: " ")
        var out: [String] = []
        if !args.isEmpty { out.append(base + " " + args) }
        out.append(base)
        if base.contains("_") {
            let spaced = base.replacingOccurrences(of: "_", with: " ")
            if !args.isEmpty { out.append(spaced + " " + args) }
            out.append(spaced)
        }
        return out
    }
}
