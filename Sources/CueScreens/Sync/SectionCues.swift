import Foundation

/// Section calls from inputs that know only the section, not the song or the playhead: the guide track and
/// MIDI section markers. Each becomes a Churchfront Sync `section` message for the song that is current, so
/// the slides follow exactly as they do for a playback app that sends sections.
///
/// The song is the service's: the song open for the operator, else the song whose slide is live, else the
/// current service's selected item. A section call puts up its group's first slide, timed song or not, because
/// with only section calls there is no playhead to place the rest by. While a playback app (Director) is playing
/// and sending its own playhead, these calls are left out: two clocks would fight over the screen.
@MainActor
enum SectionCues {
    /// The song a section call is for.
    static func currentSong() -> Presentation? {
        let store = Store.shared
        func song(_ id: UUID?) -> Presentation? { id.flatMap { store.presentation($0) }.flatMap { $0.kind == .song ? $0 : nil } }
        if let p = song(UIState.shared.presentationID) { return p }
        if let p = song(Live.shared.slide?.presentationID) { return p }
        if let pl = store.currentPlaylist, let i = UIState.shared.itemIndex, pl.items.indices.contains(i),
           case .presentation(let id) = pl.items[i].kind, let p = song(id) { return p }
        return nil
    }

    private static var warnedPlaying = false

    /// A section call. `name` nil means "the next section", for a count with no name or a "next" marker.
    /// Returns what it did, for the input's own list.
    @discardableResult
    static func call(_ name: String?, source: String) -> String {
        let sync = PlaybackSync.shared
        guard Store.shared.show.control.followPlayback else { return "slides don't follow (Sync panel)" }
        if sync.playing, !sync.directors.isEmpty || !sync.peers.isEmpty {
            if !warnedPlaying { warnedPlaying = true; Live.shared.log("\(source): a playback app is playing and leads the slides, so its calls are left out") }
            return "left to the playback app"
        }
        warnedPlaying = false
        guard let p = currentSong() else { return "no song open" }
        let starts = p.ordered().filter { $0.slideIndex == 0 }
        let liveIndex = Live.shared.slide?.presentationID == p.id ? (Live.shared.slide?.index ?? -1) : -1
        // Where the screen is, among the section starts.
        let at = starts.lastIndex(where: { $0.index <= liveIndex }) ?? -1
        let target: String
        if let name {
            guard let g = GuideCalls.group(for: name, in: starts.map(\.group.name), after: at) else {
                return "\(p.name) has no \(name)"
            }
            target = g.name
        } else {
            guard starts.indices.contains(at + 1) else { return "\(p.name) has no next section" }
            target = starts[at + 1].group.name
        }
        let msg: [String: Any] = ["type": "section", "title": p.name, "presentation_id": p.id.uuidString,
                                  "name": target, "fire": true, "source": source]
        if let d = try? JSONSerialization.data(withJSONObject: msg) { sync.receive(d, from: nil) }
        return "\(p.name): \(target)"
    }
}

@MainActor
extension MIDISections {
    /// A channel message from any MIDI source: true when it was a section marker (so nothing else acts on it).
    static func handle(_ m: MIDIService.Message, source: String) -> Bool {
        let c = Store.shared.show.control
        guard c.midiSectionsEnabled,
              let mark = marker(status: m.kind == .programChange ? 0xC : (m.kind == .noteOn ? 0x9 : 0), channel: m.channel, number: m.number, velocity: m.value,
                                wantChannel: c.midiSectionChannel, names: c.midiSections) else { return false }
        switch mark {
        case .section(let n): SectionCues.call(n, source: "MIDI \(source)")
        case .next: SectionCues.call(nil, source: "MIDI \(source)")
        }
        return true
    }
}
