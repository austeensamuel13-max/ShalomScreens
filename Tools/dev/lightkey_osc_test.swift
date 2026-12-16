// Headless test for Lightkey cues from slides and macros. Never starts CueScreens or Lightkey.
//
// Build:
//   swiftc -O -parse-as-library Tools/dev/lightkey_osc_test.swift Sources/CueScreens/Control/OSC.swift \
//     Sources/CueScreens/Control/Lightkey.swift -o /tmp/lightkey_osc_test
// Run:
//   /tmp/lightkey_osc_test [port]     (default 21600; refuses when something already listens there, such as Lightkey)
//
// Builds the action's address the way the editor does, encodes it with CueScreens's OSC encoder, sends it as
// Outbound.datagram does (a Network.framework UDP connection), hears it on a local UDP socket, and compares the
// bytes with the packet proven to fire a Lightkey cue (a known-good packet:
// the address padded, then "," padded, no arguments).
import Foundation
import Network

func proven(_ path: String) -> Data {
    func pad(_ b: [UInt8]) -> [UInt8] { b + [UInt8](repeating: 0, count: 4 - b.count % 4) }
    return Data(pad(Array(path.utf8)) + pad(Array(",".utf8)))
}

@main
struct Main {
    static func main() async {
        let port = CommandLine.arguments.count > 1 ? Int(CommandLine.arguments[1]) ?? Lightkey.port : Lightkey.port
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = UInt16(port).bigEndian; addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { print("UDP \(port) is in use (Lightkey?); nothing sent"); return }
        var tv = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        print("Listening on 127.0.0.1:\(port)")

        var ok = 0
        let cases = [("Programming Panel", "All Wash"), ("Songs", "Verse"), ("Service", "Walk In")]
        for (page, cue) in cases {
            let a = Lightkey.address(page: page, cue: cue)
            let parsed = Lightkey.parse(a)
            let data = OSC.encode(address: a, args: [])
            // As Outbound.datagram sends it.
            let conn = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!, using: .udp)
            conn.start(queue: .global())
            conn.send(content: data, completion: .contentProcessed { _ in conn.cancel() })
            var buf = [UInt8](repeating: 0, count: 2048)
            let n = recv(fd, &buf, buf.count, 0)
            let got = n > 0 ? Data(buf[0..<n]) : Data()
            let decoded = OSC.decode(got).first
            let same = got == proven(a)
            if same && decoded?.address == a && decoded?.args.isEmpty == true && parsed?.page == page && parsed?.cue == cue { ok += 1 }
            print("  \(a)\n    heard \(got.count) bytes: \(got.map { String(format: "%02x", $0) }.joined(separator: " "))")
            print("    decoded address \(decoded?.address ?? "none"), \(decoded?.args.count ?? -1) arguments; same bytes as the proven packet: \(same); editor reads back page \"\(parsed?.page ?? "")\" cue \"\(parsed?.cue ?? "")\"")
        }
        print("Other OSC addresses are not taken for Lightkey cues: /cue/go -> \(Lightkey.parse("/cue/go") == nil ? "plain OSC" : "WRONG")")
        print("RESULT \(ok) of \(cases.count) heard as sent")
        close(fd)
    }
}
