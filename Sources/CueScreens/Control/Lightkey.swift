import Foundation

/// Lightkey cues from slides and macros. A church keeping Lightkey fires its cues from CueScreens
/// without a MIDI bus: Lightkey takes OSC on UDP 21600 and
/// `/live/<Page>/cue/<Cue>/activate` puts a cue live (proven from this Mac on). It is an ordinary OSC action
/// (`Action.sendOSC`, any host and port); this only builds and reads the address, so the editor can ask for the
/// page and cue by name.
enum Lightkey {
    static let port = 21600

    static func address(page: String, cue: String) -> String {
        "/live/\(page.trimmingCharacters(in: .whitespaces))/cue/\(cue.trimmingCharacters(in: .whitespaces))/activate"
    }

    /// The page and cue of a Lightkey cue address, or nil for any other OSC address.
    static func parse(_ address: String) -> (page: String, cue: String)? {
        let parts = address.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        // "", "live", page, "cue", cue, "activate"
        guard parts.count == 6, parts[0].isEmpty, parts[1] == "live", parts[3] == "cue", parts[5] == "activate" else { return nil }
        return (parts[2], parts[4])
    }
}
