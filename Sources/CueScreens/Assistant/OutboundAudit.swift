import Foundation

/// Every place the library's macros and slide actions send to off this Mac (HTTP addresses and TCP, UDP, OSC
/// and RossTalk host:ports). Used to ask the operator before Claude adds a new one (AssistantTools.run).
enum OutboundAudit {
    @MainActor
    static func destinations(_ store: Store) -> Set<String> {
        var found = Set<String>()
        let enc = JSONEncoder(), dec = JSONDecoder()
        var roots: [Any] = []
        if let d = try? enc.encode(store.show), let o = try? JSONSerialization.jsonObject(with: d) { roots.append(o) }
        if let d = try? enc.encode(store.presentations), let o = try? JSONSerialization.jsonObject(with: d) { roots.append(o) }
        // An action is stored as {"case": {its values}}. Anything shaped like that is decoded as an Action and
        // asked where it sends, so every kind of action is covered, including ones added later.
        func walk(_ v: Any) {
            if let d = v as? [String: Any] {
                if d.count == 1, d.values.first is [String: Any],
                   let data = try? JSONSerialization.data(withJSONObject: d),
                   let a = try? dec.decode(Action.self, from: data), let dest = a.destination {
                    found.insert(dest)
                }
                for x in d.values { walk(x) }
            } else if let a = v as? [Any] {
                for x in a { walk(x) }
            }
        }
        roots.forEach(walk)
        found.remove("")
        return found
    }
}

extension Action {
    /// Where this action sends off this Mac, or nil when it stays here. No default case: a new action
    /// has to say whether it sends anywhere before the app builds.
    var destination: String? {
        switch self {
        case .http(_, let url, _): return url.trimmingCharacters(in: .whitespaces)
        case .sendTCP(let h, let p, _): return "TCP \(h):\(p)"
        case .sendUDP(let h, let p, _): return "UDP \(h):\(p)"
        case .sendOSC(let h, let p, _, _): return "OSC \(h):\(p)"
        case .sendRossTalk(let h, let p, _): return "RossTalk \(h):\(p)"
        // MIDI goes to a port set up on this Mac (a network MIDI session is one the operator made in Audio MIDI Setup).
        case .sendMIDI: return nil
        case .next, .previous, .nextItem, .previousItem, .triggerSlide, .triggerPlaylistItem, .triggerGroup,
             .clearAll, .clear, .clearToLogo, .setLook, .setStageLayout, .macro, .toggleProp, .showMessage,
             .hideMessage, .stageMessage, .hideStageMessage, .startTimer, .stopTimer, .resetTimer, .playMedia,
             .canvasMedia, .spanCanvas, .playAudioPlaylist, .nextTrack, .stopAudio, .pauseMedia, .resumeMedia,
             .wait, .showMode:
            return nil
        }
    }
}
