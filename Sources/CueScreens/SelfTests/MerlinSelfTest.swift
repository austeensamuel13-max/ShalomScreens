// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import Foundation
import AppKit

/// Checks for the Merlin bridge's pure logic: CUESCREENS_MERLINTEST=<report.json>
/// on a throwaway library (CUESCREENS_LIBRARY). Opens no ports (MerlinBridge
/// refuses to start in a test copy), so it can run beside the operator's own.
/// Writes every check as true or false plus "failed", then quits.
@MainActor
enum MerlinSelfTest {
    static func runIfAsked() {
        guard let arg = ProcessInfo.processInfo.environment["CUESCREENS_MERLINTEST"] else { return }
        let out = arg == "1" ? Store.shared.root.appendingPathComponent("merlin-report.json").path : arg
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            var r: [String: Any] = [:]
            func check(_ name: String, _ ok: Bool) { r[name] = ok }

            // Pairing token compare.
            check("token exact matches", MerlinBridge.tokenMatches("abc123", "abc123"))
            check("token wrong refused", !MerlinBridge.tokenMatches("abc124", "abc123"))
            check("token prefix refused", !MerlinBridge.tokenMatches("abc12", "abc123"))
            check("token longer refused", !MerlinBridge.tokenMatches("abc1234", "abc123"))
            check("empty expected refused", !MerlinBridge.tokenMatches("", ""))
            check("empty given refused", !MerlinBridge.tokenMatches("", "abc123"))

            // Who may connect: this Mac always; remote only listed, never blank.
            let listed = ["100.64.0.9"]
            check("local allowed", MerlinBridge.peerAllowed(host: "127.0.0.1", isLocal: true, allowRemote: false, allowedHosts: []))
            check("remote off refused", !MerlinBridge.peerAllowed(host: "100.64.0.9", isLocal: false, allowRemote: false, allowedHosts: listed))
            check("blank list refused", !MerlinBridge.peerAllowed(host: "100.64.0.9", isLocal: false, allowRemote: true, allowedHosts: []))
            check("listed allowed", MerlinBridge.peerAllowed(host: "100.64.0.9", isLocal: false, allowRemote: true, allowedHosts: listed))
            check("unlisted refused", !MerlinBridge.peerAllowed(host: "100.64.0.10", isLocal: false, allowRemote: true, allowedHosts: listed))
            check("ipv4-mapped listed allowed", MerlinBridge.peerAllowed(host: "::ffff:100.64.0.9", isLocal: false, allowRemote: true, allowedHosts: listed))

            // One-click pairing: only tailnet/loopback may knock, only in-window.
            check("tailnet low edge", MerlinBridge.isTailnetAddress("100.64.0.1"))
            check("tailnet high edge", MerlinBridge.isTailnetAddress("100.127.255.254"))
            check("below tailnet refused", !MerlinBridge.isTailnetAddress("100.63.0.1"))
            check("above tailnet refused", !MerlinBridge.isTailnetAddress("100.128.0.1"))
            check("lan not tailnet", !MerlinBridge.isTailnetAddress("192.168.1.20"))
            check("ipv4-mapped tailnet", MerlinBridge.isTailnetAddress("::ffff:100.64.0.9"))
            check("tailnet ipv6", MerlinBridge.isTailnetAddress("fd7a:115c:a1e0::1"))
            check("garbage not tailnet", !MerlinBridge.isTailnetAddress("100.64.0"))
            check("pair in window tailnet", MerlinBridge.pairingPeerAllowed(host: "100.64.0.9", windowOpen: true))
            check("pair in window loopback", MerlinBridge.pairingPeerAllowed(host: "127.0.0.1", windowOpen: true))
            check("pair outside window refused", !MerlinBridge.pairingPeerAllowed(host: "100.64.0.9", windowOpen: false))
            check("pair lan refused in window", !MerlinBridge.pairingPeerAllowed(host: "192.168.1.20", windowOpen: true))
            // Accept appends Merlin's address, keeps existing entries, no dupes.
            check("pairing appends peer", MerlinBridge.allowedHostsAfterPairing(["192.168.1.20"], peer: "100.64.0.9") == ["192.168.1.20", "100.64.0.9"])
            check("pairing keeps blank start", MerlinBridge.allowedHostsAfterPairing([], peer: "100.64.0.9") == ["100.64.0.9"])
            check("pairing no duplicate", MerlinBridge.allowedHostsAfterPairing(["100.64.0.9"], peer: "::ffff:100.64.0.9") == ["100.64.0.9"])
            check("pairing loopback not listed", MerlinBridge.allowedHostsAfterPairing([], peer: "127.0.0.1") == [])

            // Confirmation questions and instructions name Merlin; Claude's are untouched.
            check("question names Merlin", MerlinBridge.merlinQuestion("Let Claude delete it?") == "Let Merlin delete it?")
            check("merlin instructions name the fork", MerlinBridge.instructions.contains("Shalom Screens"))
            check("claude instructions unchanged", Connector.instructions.contains("Churchfront Screens"))

            // Settings: an old library (no Merlin fields) decodes to off, port 57135.
            if let old = try? JSONDecoder().decode(ControlSettings.self, from: Data("{}".utf8)) {
                check("old library merlin off", !old.merlinEnabled)
                check("old library merlin port", old.merlinPort == 57135)
            } else {
                check("old library decodes", false)
            }
            var on = ControlSettings()
            on.merlinEnabled = true
            on.merlinPort = 57199
            if let data = try? JSONEncoder().encode(on),
               let back = try? JSONDecoder().decode(ControlSettings.self, from: data) {
                check("merlin settings round trip", back.merlinEnabled && back.merlinPort == 57199)
            } else {
                check("merlin settings round trip", false)
            }

            r["failed"] = r.filter { ($0.value as? Bool) == false }.map(\.key).sorted()
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
        }
    }
}
#endif
