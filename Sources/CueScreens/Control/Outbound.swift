import Foundation
import CoreMIDI
import Network

/// Sends the outbound actions: MIDI, TCP, UDP, OSC, RossTalk and HTTP.
/// Every send is fire and forget; failures go to the activity log.
@MainActor final class Outbound {
    static let shared = Outbound()

    nonisolated static let queue = DispatchQueue(label: "cuescreens.outbound")

    func send(_ action: Action) {
        switch action {
        case .sendMIDI(let port, let kind, let channel, let number, let value):
            sendMIDI(port: port, kind: kind, channel: channel, number: number, value: value)
        case .sendTCP(let host, let port, let text):
            Outbound.stream(host: host, port: port, data: Data((text + "\r\n").utf8), label: "TCP")
        case .sendUDP(let host, let port, let text):
            Outbound.datagram(host: host, port: port, data: Data(text.utf8), label: "UDP")
        case .sendOSC(let host, let port, let address, let args):
            Outbound.datagram(host: host, port: port, data: OSC.encode(address: address, args: args), label: "OSC")
        case .sendRossTalk(let host, let port, let command):
            Outbound.stream(host: host, port: port > 0 ? port : 7788,
                            data: Data((command + "\r\n").utf8), label: "RossTalk")
        case .http(let method, let url, let body):
            Outbound.request(method: method, url: url, body: body)
        default:
            break
        }
    }

    // MARK: MIDI

    func sendMIDI(port: String, kind: MIDIMessageKind, channel: Int, number: Int, value: Int) {
        guard let out = MIDIService.shared.outputPort() else {
            Live.shared.log("MIDI out: CoreMIDI is not available")
            return
        }
        let all = MIDIService.destinations()
        guard !all.isEmpty else {
            Live.shared.log("MIDI out: no MIDI destinations on this Mac")
            return
        }
        var targets = all
        let wanted = port.trimmingCharacters(in: .whitespaces)
        if !wanted.isEmpty {
            let hits = all.filter { MIDIService.endpoint($0, isNamed: wanted) }
            guard !hits.isEmpty else {
                // Never guess: sending to every port could fire unrelated gear.
                Live.shared.log("MIDI out: no destination named \"\(wanted)\", nothing sent")
                return
            }
            targets = hits
        }
        let word = Outbound.midiWord(kind: kind, channel: channel, number: number, value: value)
        for dest in targets {
            var list = MIDIEventList()
            withUnsafeMutablePointer(to: &list) { lp in
                var w = word
                let pkt = MIDIEventListInit(lp, ._1_0)
                _ = MIDIEventListAdd(lp, MemoryLayout<MIDIEventList>.size, pkt, 0, 1, &w)
                let err = MIDISendEventList(out, dest, lp)
                if err != noErr { Live.shared.log("MIDI out: send failed (\(err))") }
            }
        }
    }

    /// A UMP MIDI 1.0 channel voice message on group 0.
    nonisolated static func midiWord(kind: MIDIMessageKind, channel: Int, number: Int, value: Int) -> UInt32 {
        let ch = UInt32(min(16, max(1, channel)) - 1)
        let d1 = UInt32(min(127, max(0, number)))
        let d2 = UInt32(min(127, max(0, value)))
        let status: UInt32
        switch kind {
        case .noteOn: status = 0x90 | ch
        case .noteOff: status = 0x80 | ch
        case .controlChange: status = 0xB0 | ch
        case .programChange: status = 0xC0 | ch
        }
        return (0x2 << 28) | (status << 16) | (d1 << 8) | (kind == .programChange ? 0 : d2)
    }

    // MARK: Network

    nonisolated static func port(_ p: Int) -> NWEndpoint.Port? {
        guard p > 0, p < 65536 else { return nil }
        return NWEndpoint.Port(rawValue: UInt16(p))
    }

    /// Connects, sends, closes. Gives up after five seconds.
    nonisolated static func stream(host: String, port: Int, data: Data, label: String) {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty, let p = Outbound.port(port) else {
            controlLog("\(label): \(host):\(port) is not a valid address")
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(h), port: p, using: .tcp)
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                conn.send(content: data, completion: .contentProcessed { err in
                    if let err { controlLog("\(label) \(h):\(port): send failed, \(err.localizedDescription)") }
                    conn.cancel()
                })
            case .waiting(let err), .failed(let err):
                controlLog("\(label) \(h):\(port): could not connect, \(err.localizedDescription)")
                conn.cancel()
            case .cancelled:
                conn.stateUpdateHandler = nil
            default:
                break
            }
        }
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) {
            switch conn.state {
            case .cancelled, .failed: break
            case .ready: conn.cancel()
            default:
                controlLog("\(label) \(h):\(port): timed out")
                conn.cancel()
            }
        }
    }

    nonisolated static func datagram(host: String, port: Int, data: Data, label: String) {
        let h = host.trimmingCharacters(in: .whitespaces)
        guard !h.isEmpty, let p = Outbound.port(port) else {
            controlLog("\(label): \(host):\(port) is not a valid address")
            return
        }
        let conn = NWConnection(host: NWEndpoint.Host(h), port: p, using: .udp)
        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                conn.send(content: data, completion: .contentProcessed { err in
                    if let err { controlLog("\(label) \(h):\(port): send failed, \(err.localizedDescription)") }
                    conn.cancel()
                })
            case .waiting(let err), .failed(let err):
                controlLog("\(label) \(h):\(port): \(err.localizedDescription)")
                conn.cancel()
            case .cancelled:
                conn.stateUpdateHandler = nil
            default:
                break
            }
        }
        conn.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 5) { conn.cancel() }
    }

    nonisolated static func request(method: String, url: String, body: String) {
        guard let u = URL(string: url.trimmingCharacters(in: .whitespaces)),
              let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            controlLog("HTTP: \"\(url)\" is not a valid address")
            return
        }
        var req = URLRequest(url: u, timeoutInterval: 10)
        let m = method.trimmingCharacters(in: .whitespaces).uppercased()
        req.httpMethod = m.isEmpty ? "GET" : m
        if !body.isEmpty, req.httpMethod != "GET", req.httpMethod != "HEAD" {
            req.httpBody = Data(body.utf8)
            let t = body.trimmingCharacters(in: .whitespaces)
            req.setValue(t.hasPrefix("{") || t.hasPrefix("[") ? "application/json" : "text/plain",
                         forHTTPHeaderField: "Content-Type")
        }
        let label = "\(req.httpMethod ?? "GET") \(u.absoluteString)"
        URLSession.shared.dataTask(with: req) { _, response, error in
            if let error {
                controlLog("HTTP \(label): \(error.localizedDescription)")
            } else if let r = response as? HTTPURLResponse, !(200..<300).contains(r.statusCode) {
                controlLog("HTTP \(label): status \(r.statusCode)")
            }
        }.resume()
    }
}

/// Logs to the activity log from any thread.
func controlLog(_ s: String) {
    if Thread.isMainThread {
        MainActor.assumeIsolated { Live.shared.log(s) }
    } else {
        DispatchQueue.main.async { MainActor.assumeIsolated { Live.shared.log(s) } }
    }
}

/// Runs a main actor body from any thread, in order.
func onMain(_ body: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async { MainActor.assumeIsolated { body() } }
}
