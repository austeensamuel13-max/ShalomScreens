import Foundation
import Network

/// Who may control Churchfront Screens over the network (RossTalk, TCP, UDP, OSC, HTTP and Sync).
///
/// This Mac (loopback) is always allowed, so Companion or a Stream Deck on the same Mac keeps working.
/// Other computers are refused unless "Accept control from other computers" is on in Setup, and then
/// only the addresses listed there (an empty list is any address on the network). The listeners ask
/// before they read a byte, so a refused computer never reaches a command.
enum NetAccess {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var remoteAllowed = false
    nonisolated(unsafe) private static var hosts: Set<String> = []

    /// Longest single message (one line) any network reader keeps collecting before it drops the connection.
    /// Sync and Director messages are small JSON; a peer that never sends a newline can't use up memory.
    static let maxMessageBytes = 4 << 20

    /// Called whenever the control settings are applied.
    static func update(_ c: ControlSettings) {
        let list = Set(c.allowedHosts.map(normal).filter { !$0.isEmpty })
        lock.lock(); remoteAllowed = c.allowRemoteControl; hosts = list; lock.unlock()
    }

    static func allows(_ endpoint: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = endpoint else { return false }
        return allows(host: "\(host)")
    }

    /// A connection we made (or took) is judged by the address it actually reached. A Bonjour service name
    /// says nothing about which computer answered, so before it's connected this refuses.
    static func allows(_ c: NWConnection) -> Bool {
        if let remote = c.currentPath?.remoteEndpoint { return allows(remote) }
        return allows(c.endpoint)
    }

    static func allows(host raw: String) -> Bool {
        let h = normal(raw)
        if isLoopback(h) || isThisMac(h) { return true }
        lock.lock(); defer { lock.unlock() }
        guard remoteAllowed else { return false }
        return hosts.isEmpty || hosts.contains(h)
    }

    /// One of this Mac's own addresses. Bonjour often resolves an app on the same Mac to the Mac's network
    /// address rather than loopback, and that app is still "this Mac". A TCP peer can't pose as one of these,
    /// since the handshake answers to the real address.
    static func isThisMac(_ raw: String) -> Bool {
        let h = normal(raw)
        guard !h.isEmpty else { return false }
        return localAddresses().contains(h)
    }

    nonisolated(unsafe) private static var cachedLocal: (at: Date, set: Set<String>) = (.distantPast, [])

    static func localAddresses() -> Set<String> {
        lock.lock()
        if Date().timeIntervalSince(cachedLocal.at) < 10 { let s = cachedLocal.set; lock.unlock(); return s }
        lock.unlock()
        var found = Set<String>()
        var list: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&list) == 0, let first = list {
            var p: UnsafeMutablePointer<ifaddrs>? = first
            while let a = p {
                if let sa = a.pointee.ifa_addr {
                    var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let len = socklen_t(sa.pointee.sa_family == UInt8(AF_INET6) ? MemoryLayout<sockaddr_in6>.size : MemoryLayout<sockaddr_in>.size)
                    if [UInt8(AF_INET), UInt8(AF_INET6)].contains(sa.pointee.sa_family),
                       getnameinfo(sa, len, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 {
                        found.insert(normal(String(cString: text)))
                    }
                }
                p = a.pointee.ifa_next
            }
            freeifaddrs(first)
        }
        lock.lock(); cachedLocal = (Date(), found); lock.unlock()
        return found
    }

    static func isLoopback(_ raw: String) -> Bool {
        let h = normal(raw)
        return h == "::1" || h.hasPrefix("127.") || h == "localhost"
    }

    /// "::ffff:192.168.1.20%en0" and " 192.168.1.20 " are both 192.168.1.20.
    static func normal(_ raw: String) -> String {
        var h = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let pct = h.firstIndex(of: "%") { h = String(h[..<pct]) }
        if h.hasPrefix("[") && h.hasSuffix("]") { h = String(h.dropFirst().dropLast()) }
        if h.hasPrefix("::ffff:"), h.dropFirst(7).contains(".") { h = String(h.dropFirst(7)) }
        return h
    }
}
