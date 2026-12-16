import Foundation
import Network

/// RossTalk in: line based ASCII over TCP (default port 7788), as sent by a
/// Ross Carbonite, Acuity or DashBoard. `GPI <n>` and `CC <bank>:<number>`
/// go to the mappings; any other line (NEXT, CLEAR ALL...) is a text command.
enum RossTalk {
    static func makeServer() -> TCPLineServer {
        TCPLineServer(name: "RossTalk") { line, _ in
            handle(line)
            return nil                          // RossTalk expects no reply
        }
    }

    @MainActor
    static func handle(_ line: String) {
        let source = "RossTalk"
        if let trigger = trigger(line) {
            if !ControlRouter.handle(trigger, source: source) {
                Live.shared.log("\(source): \(trigger.title) has no mapping")
            }
            return
        }
        TextCommand.run(line, source: source)
    }

    /// `GPI 3`, `CC 2:14` (also `CC 2 14`, `CC 2,14`).
    nonisolated static func trigger(_ line: String) -> ControlTrigger? {
        let parts = line.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0 == " " || $0 == ":" || $0 == "," || $0 == "\t" })
            .map { $0.uppercased() }
        guard let head = parts.first else { return nil }
        if head == "GPI", parts.count == 2, let n = Int(parts[1]) { return .rossGPI(n) }
        if head == "CC", parts.count == 3, let b = Int(parts[1]), let n = Int(parts[2]) {
            return .rossCC(bank: b, number: n)
        }
        return nil
    }
}
