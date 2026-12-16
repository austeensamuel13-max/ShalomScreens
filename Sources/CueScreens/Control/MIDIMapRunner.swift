import Foundation

/// The MIDI note map: a note on the map's channel runs its function, with
/// the velocity as the number for the indexed ones. Its default note numbers
/// follow the layout in ProPresenter's published MIDI settings, so a show or a
/// controller set up for that layout drives this app unchanged. "Select" notes
/// only choose what the next "trigger" note acts on: Select playlist 2, Select
/// playlist item 4, Trigger slide 1. Off in a new library.
@MainActor
enum MIDIMapRunner {
    // What the select notes have chosen. Not saved; a fresh launch starts on
    // the playlist the operator is looking at and the first collections.
    private static var playlistID: UUID?
    private static var itemIndex: Int?
    private static var audioPlaylistID: UUID?
    private static var propCollection = 1
    private static var macroCollection = 1

    /// True when the note belonged to the map, so nothing else acts on it.
    static func handle(_ m: MIDIService.Message, source: String) -> Bool {
        guard m.kind == .noteOn, m.value > 0 else { return false }
        let map = Store.shared.show.control.midiMap
        guard map.enabled, m.channel == map.channel, map.source.isEmpty || map.source == source,
              let f = MIDIMapFunction.allCases.first(where: { map.note($0) == m.number }) else { return false }
        run(f, m.value, source: "MIDI map, \(source)")
        return true
    }

    /// One function with its number (the note's velocity, 1 based).
    static func run(_ f: MIDIMapFunction, _ n: Int, source: String) {
        let live = Live.shared, store = Store.shared, show = store.show
        func pick<T>(_ list: [T]) -> T? { list.indices.contains(n - 1) ? list[n - 1] : nil }
        func act(_ a: Action) { live.perform(a, source: source) }
        func miss(_ what: String) { live.log("\(source): \(f.title) \(n): there is no \(what) \(n)") }

        switch f {
        case .clearAll: act(.clearAll)
        case .clearSlide: act(.clear(.slide))
        case .clearMedia: act(.clear(.media))
        case .clearAnnouncements: act(.clear(.announcements))
        case .clearProps: act(.clear(.props))
        case .clearMessages: act(.clear(.messages))
        case .clearAudio: act(.stopAudio)
        case .clearToLogo: act(.clearToLogo)

        case .startTimer, .stopTimer, .resetTimer:
            guard let t = pick(show.timers) else { return miss("timer") }
            act(f == .startTimer ? .startTimer(t.id) : f == .stopTimer ? .stopTimer(t.id) : .resetTimer(t.id))

        case .selectPlaylist:
            guard let pl = pick(store.numberedPlaylists) else { return miss("playlist") }   // newest is 1
            playlistID = pl.id
            itemIndex = nil
            UIState.shared.playlistID = pl.id
        case .selectPlaylistItem:
            // Numbered as the playlist shows them, headers included.
            guard let pl = currentPlaylist, pl.items.indices.contains(n - 1) else { return miss("playlist item") }
            itemIndex = n - 1
            let ui = UIState.shared
            ui.playlistID = pl.id
            if case .presentation(let pid) = pl.items[n - 1].kind { ui.presentationID = pid }
            ui.itemIndex = n - 1
            ui.playlistScroll = pl.items[n - 1].id
        case .triggerSlide:
            if let pl = currentPlaylist, let i = itemIndex, pl.items.indices.contains(i), case .presentation(let pid) = pl.items[i].kind {
                act(.triggerPlaylistItem(playlist: pl.id, item: i, slide: n - 1))
            } else if let pid = UIState.shared.presentationID {
                act(.triggerSlide(presentation: pid, index: n - 1))
            } else {
                miss("playlist item chosen for slide")
            }

        case .triggerMedia:
            guard let m = pick(show.media) else { return miss("media bin item") }
            act(.playMedia(m))
        case .selectAudioPlaylist:
            guard let a = pick(show.audioPlaylists) else { return miss("audio playlist") }
            audioPlaylistID = a.id
        case .triggerAudio:
            let list = show.audioPlaylists.first { $0.id == audioPlaylistID } ?? show.audioPlaylists.first
            guard let t = list.flatMap({ $0.tracks.indices.contains(n - 1) ? $0.tracks[n - 1] : nil }) else { return miss("audio track") }
            act(.playMedia(t))

        case .selectPropCollection: propCollection = n
        case .toggleProp:
            guard let id = member(n, of: show.propCollections, chosen: propCollection, all: show.props.map(\.id)) else { return miss("overlay") }
            act(.toggleProp(id))
        case .selectMacroCollection: macroCollection = n
        case .triggerMacro:
            guard let id = member(n, of: show.macroCollections, chosen: macroCollection, all: show.macros.map(\.id)) else { return miss("macro") }
            act(.macro(id))
        }
    }

    private static var currentPlaylist: Playlist? {
        let store = Store.shared
        return store.playlist(playlistID) ?? store.playlist(UIState.shared.playlistID) ?? store.currentPlaylist
    }

    /// The nth member of the chosen collection; with no collections at all,
    /// the nth of everything, in order.
    private static func member(_ n: Int, of collections: [ItemCollection], chosen: Int, all: [UUID]) -> UUID? {
        let list = collections.isEmpty ? all : (collections.indices.contains(chosen - 1) ? collections[chosen - 1].items.filter(all.contains) : [])
        return list.indices.contains(n - 1) ? list[n - 1] : nil
    }
}
