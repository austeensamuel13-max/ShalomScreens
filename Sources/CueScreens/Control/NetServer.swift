import Foundation
import Network

/// A Network.framework listener with its connections, on its own queue.
/// Subclasses read from connections in `accepted`. All state lives on
/// `queue`; `start` and `stop` may be called from any thread.
class NetServer: @unchecked Sendable {
    let name: String
    let queue: DispatchQueue
    var maxConnections = 64

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var order: [ObjectIdentifier] = []
    private var port = 0
    private var udp = false
    private var generation = 0

    init(name: String) {
        self.name = name
        self.queue = DispatchQueue(label: "cuescreens.control.\(name.lowercased())")
    }

    func start(port: Int, udp: Bool) {
        queue.sync {
            self.port = port
            self.udp = udp
            generation += 1
            open(attempt: 0, generation: generation)
        }
    }

    func stop() {
        queue.sync {
            generation += 1
            closeAll()
        }
        report("Off")
    }

    // MARK: Listener (on queue)

    private func closeAll() {
        listener?.stateUpdateHandler = nil
        listener?.newConnectionHandler = nil
        listener?.cancel()
        listener = nil
        for c in connections.values { c.cancel() }
        connections = [:]
        order = []
    }

    private func open(attempt: Int, generation gen: Int) {
        closeAll()
        guard let p = Outbound.port(port) else {
            report("Port \(port) is not valid")
            return
        }
        let params: NWParameters = udp ? .udp : .tcp
        params.allowLocalEndpointReuse = true
        let l: NWListener
        do {
            l = try NWListener(using: params, on: p)
        } catch {
            failed(error.localizedDescription, attempt: attempt, generation: gen)
            return
        }
        let port = self.port
        l.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.report("Listening on \(port)")
                controlLog("\(self.name) listening on port \(port)")
            case .failed(let err):
                l.cancel()
                self.failed(err.localizedDescription, attempt: attempt, generation: gen)
            case .waiting(let err):
                self.report("Waiting for the network: \(err.localizedDescription)")
            default:
                break
            }
        }
        l.newConnectionHandler = { [weak self] c in self?.add(c) }
        l.start(queue: queue)
        listener = l
    }

    /// A port just released by a restart can take a moment to free up.
    private func failed(_ message: String, attempt: Int, generation gen: Int) {
        guard gen == generation else { return }
        listener = nil
        if attempt < 3 {
            queue.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, gen == self.generation else { return }
                self.open(attempt: attempt + 1, generation: gen)
            }
        } else {
            report("Could not listen on \(port): \(message)")
            controlLog("\(name) could not listen on port \(port): \(message)")
        }
    }

    // MARK: Connections (on queue)

    private func add(_ c: NWConnection) {
        // Another computer only when the operator allowed it (NetAccess); refused before a byte is read.
        guard NetAccess.allows(c.endpoint) else {
            c.cancel()
            controlLog("\(name) refused \(NetServer.peer(c)): control from other computers is off or it isn't listed")
            return
        }
        let key = ObjectIdentifier(c)
        connections[key] = c
        order.append(key)
        while order.count > maxConnections, let oldest = order.first {
            order.removeFirst()
            connections.removeValue(forKey: oldest)?.cancel()
        }
        c.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled:
                c.stateUpdateHandler = nil
                self?.forget(c)
            default:
                break
            }
        }
        c.start(queue: queue)
        accepted(c)
    }

    private func forget(_ c: NWConnection) {
        let key = ObjectIdentifier(c)
        connections.removeValue(forKey: key)
        order.removeAll { $0 == key }
    }

    /// Closes every open connection the access settings no longer allow, so turning off control from other
    /// computers (or taking an address off the list) ends sessions that are already connected.
    func revalidate() {
        queue.async {
            for c in Array(self.connections.values) where !NetAccess.allows(c.endpoint) {
                controlLog("\(self.name) closed \(NetServer.peer(c)): no longer allowed by the access settings")
                self.close(c)
            }
        }
    }

    /// Closes a connection. On queue.
    func close(_ c: NWConnection) {
        c.cancel()
        forget(c)
    }

    /// Override to read from a new connection. Called on queue.
    func accepted(_ c: NWConnection) {}

    func report(_ s: String) {
        let n = name
        onMain { ControlServices.shared.setStatus(n, s) }
    }

    static func peer(_ c: NWConnection) -> String {
        switch c.endpoint {
        case .hostPort(let host, _): return "\(host)"
        default: return "\(c.endpoint)"
        }
    }
}

/// A line based TCP server: text ends in CR, LF or CRLF. Each line goes to
/// `handler` on the main actor; a returned string is sent back.
final class TCPLineServer: NetServer, @unchecked Sendable {
    typealias Handler = @MainActor (String, NWConnection) -> String?
    private let handler: Handler

    init(name: String, handler: @escaping Handler) {
        self.handler = handler
        super.init(name: name)
    }

    override func accepted(_ c: NWConnection) {
        receive(c, buffer: Data())
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            var lines: [String] = []
            while let i = buf.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                lines.append(TCPLineServer.text(buf[buf.startIndex..<i]))
                buf = Data(buf[(i + 1)...])
            }
            if isComplete, !buf.isEmpty { lines.append(TCPLineServer.text(buf)); buf = Data() }
            if buf.count > 65_536 { buf = Data() }         // no line that long is a command
            for line in lines where !line.isEmpty { self.deliver(line, on: c) }
            if isComplete || error != nil {
                // Let any replies go out first.
                self.queue.asyncAfter(deadline: .now() + 0.5) { self.close(c) }
                return
            }
            self.receive(c, buffer: buf)
        }
    }

    private func deliver(_ line: String, on c: NWConnection) {
        let handler = self.handler
        onMain {
            if let reply = handler(line, c) {
                c.send(content: Data(reply.utf8), completion: .contentProcessed { _ in })
            }
        }
    }

    static func text(_ d: Data) -> String {
        // Printable text only: drops telnet negotiation and stray control bytes.
        let bytes = d.filter { $0 >= 0x20 && $0 != 0x7F && $0 != 0xFF }
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}

/// A UDP server: every datagram goes to `handler` on the main actor.
final class UDPServer: NetServer, @unchecked Sendable {
    typealias Handler = @MainActor (Data, String) -> Void
    private let handler: Handler

    init(name: String, handler: @escaping Handler) {
        self.handler = handler
        super.init(name: name)
    }

    override func accepted(_ c: NWConnection) {
        receive(c)
    }

    private func receive(_ c: NWConnection) {
        c.receiveMessage { [weak self] data, _, _, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                let handler = self.handler
                let peer = NetServer.peer(c)
                onMain { handler(data, peer) }
            }
            if error != nil { self.close(c); return }
            self.receive(c)
        }
    }
}
