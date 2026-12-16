import Foundation
import Network

/// Churchfront Director's show feed, followed by Churchfront Sync.
///
/// Director shares its show over Bonjour (`_cfshow._tcp`, the
/// feed Churchfront Present reads): newline-delimited JSON, a `snapshot` (every song with its sections, the
/// loaded song) whenever it changes and a `transport` (song, playhead, playing) several times a second. We read
/// it and hand Sync the loaded song's sections and playhead, so a group's slides spread across its section as
/// they do for any playback app.
@MainActor
final class DirectorFeed {
    static let shared = DirectorFeed()

    private var browser: NWBrowser?
    private var connections: [String: NWConnection] = [:]
    private var endpoints: [String: NWEndpoint] = [:]       // Directors Bonjour has found, by name
    private var heard: [String: Date] = [:]                 // last message from each connection
    private var watchdog: Timer?
    private var followed = Set<String>()                    // connections that reached Director
    /// Connections acted on: Director on this Mac and an address the operator typed (`pinned`), and ones found
    /// by Bonjour once the address they reached passes NetAccess. Anyone on the network can advertise a show feed.
    private var trusted = Set<String>()
    private var pinned = Set<String>()
    private var refused: [String: Date] = [:]               // Bonjour finds NetAccess turned away, retried after a while
    private var songs: [String: [String: Any]] = [:]       // Director's songs by id
    private var loadedID: String?
    private var mappedID: String?                           // the song whose map Sync has
    private var lastPlaying = false
    private var lastRate = 1.0
    /// The loaded song's tempo as it plays (its BPM times Director's rate) and where its first downbeat is, for
    /// CueLights' effects (lights should take the tempo from Director, not a tap).
    var tempo: (bpm: Double, downbeat: Double)? {
        guard let id = mappedID, let s = songs[id], let bpm = s["bpm"] as? Double, bpm > 0 else { return nil }
        return (bpm * lastRate, (s["downbeatOffset"] as? Double) ?? 0)
    }
    /// The song's own BPM, which the playhead's beats count in (the playhead is track time).
    var trackBPM: Double? { mappedID.flatMap { songs[$0]?["bpm"] as? Double } }
    /// The presentation Director's loaded song is linked to (its Song settings), when it names one we have.
    private(set) var linkedPresentation: UUID?
    private var linkedTitle: String?

    /// Sync's song match: Director's link wins for the song it is on.
    func linked(forTitle title: String) -> UUID? { refreshLink(); return title == linkedTitle ? linkedPresentation : nil }
    /// The linked presentation was deleted (a song made from audio, replaced by an imported file):
    /// find the loaded song's presentation again, so the new copy takes over without reloading the song in Director.
    func refreshLink() {
        guard let pid = linkedPresentation, Store.shared.presentation(pid) == nil, let id = mappedID, let s = songs[id] else { return }
        linkedPresentation = Self.linked(s)
        if let n = linkedPresentation, let p = Store.shared.presentation(n) { Live.shared.log("Churchfront Tracks: \(p.name) now follows its new copy") }
    }
    private(set) var lastHeard: Date?

    /// Director's copy of the loaded song's stems, when Director runs on this Mac.
    var songFolder: URL? {
        guard let id = loadedID else { return nil }
        // CueTracks (named Churchfront Director until) moves its library on first launch.
        let music = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music")
        return ["CueTracks", "Churchfront Director"].lazy
            .map { music.appendingPathComponent("\($0)/Songs/\(id)") }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// True while Director is following a song in this presentation: its own group triggers are left to Sync.
    func drives(_ presentation: UUID) -> Bool {
        guard let t = lastHeard, Date().timeIntervalSince(t) < 2, mappedID != nil else { return false }
        return PlaybackSync.shared.presentationID == presentation
    }

    /// Director's feed is live and has a song mapped: it, not Director's group triggers, places the slides.
    var following: Bool {
        guard let t = lastHeard, Date().timeIntervalSince(t) < 2 else { return false }
        return mappedID != nil
    }

    func start() {
        guard browser == nil else { return }
        let b = NWBrowser(for: .bonjour(type: "_cfshow._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self else { return }
                self.endpoints = [:]
                for r in results { if case .service(let name, _, _, _) = r.endpoint { self.endpoints[name] = r.endpoint } }
                self.reconnect()
            }
        }
        b.start(queue: .main)
        browser = b
        // Director sends the transport about three times a second to every station. A connection that has
        // gone quiet is dead even when TCP hasn't said so (Director had closed its end, we never
        // noticed and followed nothing for hours), so drop it and connect again.
        watchdog = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                for (name, c) in self.connections where Date().timeIntervalSince(self.heard[name] ?? .distantPast) > 6 {
                    if self.followed.remove(name) != nil { Live.shared.log("Churchfront Tracks: \(name) went quiet, connecting again"); self.publish() }
                    c.stateUpdateHandler = nil
                    c.cancel()
                    self.connections[name] = nil
                }
                self.reconnect()
                ServiceSync.reapply()
            }
        }
    }

    /// One connection to every Director found. A Director on this Mac is reached over loopback: Bonjour can
    /// hand back a link-local address that comes and goes with the network interface it was found on.
    private func reconnect() {
        let here = Host.current().localizedName ?? "This Mac"
        // CUESCREENS_DIRECTOR_VIA_NETWORK=1 treats a Director on this Mac as another computer (tests the
        // Bonjour path two Macs take).
        let viaNetwork = ProcessInfo.processInfo.environment["CUESCREENS_DIRECTOR_VIA_NETWORK"] != nil
        for (name, ep) in endpoints where (viaNetwork || name != here) && connections[name] == nil
            && Date().timeIntervalSince(refused[name] ?? .distantPast) > 30 {
            connect(NWConnection(to: ep, using: .tcp), name: name, pinned: false)
        }
        // A Director at an address set by hand: networks where Bonjour doesn't cross (separate VLANs).
        let addr = Store.shared.show.control.directorAddress.trimmingCharacters(in: .whitespaces)
        if !addr.isEmpty, connections[addr] == nil, Date().timeIntervalSince(lastAddressTry) > 4 {
            lastAddressTry = Date()
            let parts = addr.split(separator: ":")
            let port = parts.count > 1 ? UInt16(parts[1]) ?? Self.port : Self.port
            connect(NWConnection(host: NWEndpoint.Host(String(parts[0])), port: NWEndpoint.Port(rawValue: port)!, using: .tcp), name: addr, pinned: true)
        }
        if viaNetwork { return }
        // Director on this Mac is tried on its fixed port whether or not Bonjour has seen it: browsing needs
        // the Local Network permission (asked again after every new build, and nothing is found until someone
        // answers), and loopback needs none.
        if connections[here] == nil, Date().timeIntervalSince(lastLocalTry) > 4 {
            lastLocalTry = Date()
            connect(NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: Self.port)!, using: .tcp), name: here, pinned: true)
        }
    }
    private var lastLocalTry = Date.distantPast
    private var lastAddressTry = Date.distantPast
    /// Who we follow, for the Sync panel.
    private func publish() { PlaybackSync.shared.directors = followed.sorted().map { "Churchfront Tracks (\($0))" } }

    /// Director's fixed show port (`ShowSync.port`).
    static let port: UInt16 = 47110

    func stop() {
        browser?.cancel(); browser = nil
        watchdog?.invalidate(); watchdog = nil
        for c in connections.values { c.stateUpdateHandler = nil; c.cancel() }
        connections = [:]; endpoints = [:]; heard = [:]; trusted = []; pinned = []; refused = [:]; songs = [:]; loadedID = nil; mappedID = nil; linkedPresentation = nil; linkedTitle = nil
    }

    /// `pinned`: Director on this Mac, or the address the operator typed in Setup. Anything else is judged
    /// once connected, by the address it reached.
    private func connect(_ c: NWConnection, name: String, pinned: Bool) {
        connections[name] = c
        heard[name] = Date()
        trusted.remove(name)
        if pinned { self.pinned.insert(name); trusted.insert(name) } else { self.pinned.remove(name) }
        c.stateUpdateHandler = { [weak self, weak c] st in
            Task { @MainActor in
                guard let self, let c, self.connections[name] === c else { return }
                switch st {
                case .ready:
                    guard self.judge(c, name: name) else { return }
                    Live.shared.log("Churchfront Tracks: following \(name)")
                    self.followed.insert(name); self.publish()
                    // Director sends its show (songs and sections) to a station that says hello, and otherwise
                    // only when the show changes: without this a station joining a loaded set never gets a map.
                    self.write(c, ["hello": ["role": "CueScreens", "name": Host.current().localizedName ?? "CueScreens", "version": 1]])
                case .failed, .cancelled:
                    self.connections[name] = nil
                    self.trusted.remove(name)
                    if self.followed.remove(name) != nil { self.publish() }
                default: break
                }
            }
        }
        c.start(queue: .main)
        read(c, name: name, buffer: Data())
    }

    /// Whether a connection is acted on. Pinned ones always are; a Bonjour find only when the address it
    /// reached passes NetAccess, otherwise it's closed and left alone for a while.
    private func judge(_ c: NWConnection, name: String) -> Bool {
        if trusted.contains(name) { return true }
        guard c.state == .ready else { return false }
        if NetAccess.allows(c) { trusted.insert(name); return true }
        if refused[name] == nil || Date().timeIntervalSince(refused[name]!) > 30 {
            Live.shared.log("Churchfront Tracks: didn't follow \(name), control from other computers is off or it isn't listed")
        }
        refused[name] = Date()
        c.stateUpdateHandler = nil
        c.cancel()
        if connections[name] === c { connections[name] = nil }
        return false
    }

    /// Drops Bonjour-found connections the access settings no longer allow (Setup changed them).
    func revalidate() {
        for (name, c) in connections where !pinned.contains(name) && c.state == .ready && !NetAccess.allows(c) {
            trusted.remove(name)
            Live.shared.log("Churchfront Tracks: stopped following \(name), no longer allowed by the access settings")
            c.stateUpdateHandler = nil
            c.cancel()
            connections[name] = nil
            if followed.remove(name) != nil { publish() }
        }
    }

    /// One message to Director, in its framing: a Swift enum as JSON, one per line.
    private func write(_ c: NWConnection, _ obj: [String: Any]) {
        guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        d.append(0x0A)
        c.send(content: d, completion: .contentProcessed { _ in })
    }

    private func read(_ c: NWConnection, name: String, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, done, err in
            Task { @MainActor in
                guard let self else { return }
                var buf = buffer
                if let data, !data.isEmpty { buf.append(data); if self.connections[name] === c { self.heard[name] = Date() } }
                let ok = self.connections[name] === c && self.judge(c, name: name)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]
                    buf = Data(buf[buf.index(after: nl)...])
                    if ok, !line.isEmpty { self.handle(Data(line)) }
                }
                if buf.count > NetAccess.maxMessageBytes {
                    c.cancel()
                    if self.connections[name] === c { self.connections[name] = nil }
                    return
                }
                if done || err != nil {
                    c.cancel()
                    if self.connections[name] === c { self.connections[name] = nil }
                    return
                }
                self.read(c, name: name, buffer: buf)
            }
        }
    }

    /// Director's messages are Swift enums: {"snapshot":{"_0":{...}}}, {"transport":{"_0":{...}}}.
    func handle(_ data: Data) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let (kind, wrapped) = obj.first, let body = (wrapped as? [String: Any])?["_0"] as? [String: Any] else { return }
        lastHeard = Date()
        switch kind {
        case "snapshot":
            for s in body["songs"] as? [[String: Any]] ?? [] { if let id = s["id"] as? String { songs[id] = s } }
            // A song id is a folder name: nothing that could reach outside the Songs folder (security review).
            loadedID = (body["loadedSongID"] as? String).flatMap { id in
                id.isEmpty || id.contains("/") || id.contains("..") || id.hasPrefix(".") ? nil : id
            }
            ServiceSync.selected = (body["selectedSetlistID"] as? String).flatMap(UUID.init(uuidString:))
            ServiceSync.loaded = loadedID
            ServiceSync.loadedItem = body["currentItemID"] as? String
            ServiceSync.apply(setlists: body["setlists"] as? [[String: Any]] ?? [], songs: songs)
            mappedID = nil                       // sections or links may have changed: map again
            if let id = loadedID { map(id) }
        case "transport":
            guard Store.shared.show.control.followPlayback else { return }
            let id = (body["songID"] as? String) ?? loadedID
            // The transport names the loaded song sooner than the snapshot does: setlist keys must skip this one now
            // (A4: right after a version switch the other version's key was written over the loaded one's).
            if let id { ServiceSync.loaded = id }
            if let id, id != mappedID { map(id) }
            if let t = body["transpose"] as? Int, t != lastTranspose { lastTranspose = t; applyKey() }
            guard mappedID != nil, let pos = body["position"] as? Double else { return }
            let playing = body["playing"] as? Bool ?? false
            // Director never rewinds by itself while not playing: every message then is "paused", so a seek while
            // paused moves the screen to the slide at the new playhead (A3: "take it from the bridge" left
            // the old words up until Play, or not, depending on timing). Sync ignores jumps in a "stopped" transport.
            let state = playing ? "playing" : "paused"
            lastPlaying = playing
            lastRate = body["rate"] as? Double ?? 1
            send(["type": "transport", "state": state, "position": pos, "rate": lastRate])
        default:
            break
        }
    }

    /// The song's sections to Sync, as a song map: each section runs to the next one, the last to the song's end.
    private func map(_ id: String) {
        guard let s = songs[id], let title = s["title"] as? String else { return }
        let duration = s["duration"] as? Double
        let secs = (s["sections"] as? [[String: Any]] ?? [])
            .compactMap { sec -> (String, Double)? in
                guard let n = sec["name"] as? String, let t = sec["start"] as? Double else { return nil }
                return (n, t)
            }
            .sorted { $0.1 < $1.1 }
        linkedPresentation = Self.linked(s); linkedTitle = title
        guard !secs.isEmpty else {
            // A song with no sections (A4: Oceans) still changes the song here, so the last song's words come
            // down and its slides (if any) follow the playhead by their own timing.
            mappedID = id
            useTiming(for: id, title: title)
            applyKey()
            send(["type": "song", "title": title])
            return
        }
        // Director's own lyrics (its Present app's), by section as Director matches them: same name, else the
        // name without its number. Sync builds a presentation from them for a song this library lacks; a song
        // it has keeps its own slides.
        let lyricGroups = (s["lyricsStore"] as? [[String: Any]] ?? []).compactMap { g -> (String, [String])? in
            guard let n = g["name"] as? String, let sl = g["slides"] as? [String] else { return nil }
            return (n, sl)
        }
        func base(_ n: String) -> String {
            n.replacingOccurrences(of: #"\s*\d+[a-z]?$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces).lowercased()
        }
        func slides(for name: String) -> [String] {
            if let g = lyricGroups.first(where: { $0.0.caseInsensitiveCompare(name) == .orderedSame }) { return g.1 }
            let same = lyricGroups.filter { base($0.0) == base(name) }
            return same.first?.1 ?? []
        }
        var out: [[String: Any]] = []
        for (i, sec) in secs.enumerated() {
            let end = i + 1 < secs.count ? secs[i + 1].1 : (duration ?? sec.1 + 30)
            var o: [String: Any] = ["name": sec.0, "start": sec.1, "end": end]
            let words = slides(for: sec.0)
            if !words.isEmpty { o["slides"] = words }
            out.append(o)
        }
        mappedID = id
        if linkedPresentation == nil { makeSlides(id) }
        useTiming(for: id, title: title)
        applyKey()
        autoTime(id)
        var m: [String: Any] = ["type": "map", "title": title, "sections": out]
        if let duration { m["length"] = duration }
        if let bpm = s["bpm"] as? Double { m["bpm"] = bpm }
        send(m)
    }

    /// A song's presentation: Director's link, then its CCLI number, then its title (`ServiceSync`).
    private static func linked(_ s: [String: Any]) -> UUID? { ServiceSync.presentation(for: s) }

    /// Director's sections for a song of this title (for slides made from audio).
    func sections(forTitle title: String) -> [SlidesFromAudio.Section] {
        guard let s = songs.values.first(where: { ($0["title"] as? String).map { ChordCharts.loose($0) == ChordCharts.loose(title) } ?? false }) else { return [] }
        return Self.sections(of: s)
    }
    static func sections(of s: [String: Any]) -> [SlidesFromAudio.Section] {
        let secs = (s["sections"] as? [[String: Any]] ?? []).compactMap { sec -> (String, Double)? in
            guard let n = sec["name"] as? String, let t = sec["start"] as? Double else { return nil }
            return (n, t)
        }.sorted { $0.1 < $1.1 }
        return secs.enumerated().map { i, x in
            SlidesFromAudio.Section(name: x.0, start: x.1, end: i + 1 < secs.count ? secs[i + 1].1 : .infinity)
        }
    }

    // MARK: Nothing to set up here: a volunteer can set up a set

    private var lastTranspose = 0
    private var timedOnce = Set<String>()

    /// The key Director plays the loaded song in (its key plus the transpose in play) is the key the stage
    /// display's chords are shown in.
    private func applyKey() {
        guard let id = mappedID, let s = songs[id], let pid = linkedPresentation, var p = Store.shared.presentation(pid),
              let base = s["originalKey"] as? String, let pc = Transpose.pitch(base) else { return }
        let key = Transpose.keys[((pc + lastTranspose) % 12 + 12) % 12]
        guard p.playKey != key else { return }
        p.playKey = key
        Store.shared.update(p)
        Live.shared.log("Churchfront Tracks: \(p.name) in \(key)")
    }

    /// Versions of one song (a studio and a live recording of one song, say) share one presentation's
    /// slides but not their timing: each Director song keeps its own, and the one loaded is the presentation's
    /// timeline. A timing made before this existed belongs to the Director song titled as the presentation.
    private func useTiming(for id: String, title: String) {
        guard let pid = linkedPresentation, var p = Store.shared.presentation(pid), p.timingSource != id else { return }
        let named = ChordCharts.loose(title) == ChordCharts.loose(p.name)
        if let src = p.timingSource {
            p.otherTimings[src] = StoredTiming(cues: p.timeline, fromMap: p.timelineFromMap)
        } else if p.timeline.isEmpty || p.timelineFromMap || named {
            p.timingSource = id                 // nothing to keep apart: this song has it
            Store.shared.update(p)
            return
        } else {
            p.otherTimings[""] = StoredTiming(cues: p.timeline, fromMap: false)
        }
        let t = p.otherTimings.removeValue(forKey: id) ?? (named ? p.otherTimings.removeValue(forKey: "") : nil)
        p.timeline = t?.cues ?? []
        p.timelineFromMap = t?.fromMap ?? false
        p.timingSource = id
        Store.shared.update(p)
        Live.shared.log("Churchfront Tracks: \(p.name) uses \(title)'s timing" + (t == nil ? " (none yet)" : ""))
    }

    /// A song Director plays that has no slides here: when its stems are on this Mac and have enough singing in
    /// them, its slides are made from them (marked to check the words) and linked to it. Once per song.
    private var madeFor = Set<String>()
    private func makeSlides(_ id: String) {
        guard Store.shared.show.control.makeSlidesFromAudio, !madeFor.contains(id), let s = songs[id],
              let title = s["title"] as? String else { return }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Churchfront Director/Songs/\(id)")
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        madeFor.insert(id)
        let key: String? = (s["originalKey"] as? String).flatMap { Transpose.pitch($0) != nil ? $0 : nil }
        let ccli = (s["ccliNumber"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        Live.shared.log("Churchfront Tracks: \(title) has no slides here; making them from its stems")
        Task { @MainActor in
            do {
                let r = try await SlidesFromAudio.make(title: title, picked: [folder], sections: Self.sections(of: s), ccli: ccli, key: key)
                Store.shared.editShow { $0.directorLinks[id] = r.presentation.id }
                self.mappedID = nil                       // map again: now it has slides
            } catch { Live.shared.log("Churchfront Tracks: \(error.localizedDescription)") }
        }
    }

    /// A song Director sends whose slides have no timing of their own yet: when Director's stems are on this Mac,
    /// listen to them once and time the slides to where they're sung. Kept only when most of the words were heard
    /// (a track with no lead vocal stem hears little); otherwise the slides stay spread across Director's sections.
    private func s(_ id: String) -> String { songs[id]?["title"] as? String ?? "This song" }
    private func autoTime(_ id: String) {
        guard !timedOnce.contains(id), let pid = linkedPresentation, let p = Store.shared.presentation(pid),
              p.timeline.isEmpty || p.timelineFromMap else { return }
        let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Churchfront Director/Songs/\(id)")
        guard FileManager.default.fileExists(atPath: folder.path) else { return }
        timedOnce.insert(id)
        // Nothing to listen to (a guide and instruments only): say so plainly; its slides follow Director's sections.
        guard !LyricTiming.sources([folder]).isEmpty else {
            Live.shared.log("Churchfront Tracks: \(s(id)) has no vocal stem, so its slides follow Churchfront Tracks' sections.")
            return
        }
        Live.shared.log("Churchfront Tracks: timing \(p.name) from its stems")
        Task { @MainActor in
            do {
                let r = try await LyricTiming.run(presentation: pid, picked: [folder], bpm: nil, save: false) { _ in }
                guard var q = Store.shared.presentation(pid) else { return }
                guard r.worded == 0 || Double(r.heard) / Double(r.worded) >= 0.5 else {
                    Live.shared.log("Churchfront Tracks: \(p.name)'s stems have too few words to hear (\(r.heard) of \(r.worded)); its slides follow Churchfront Tracks' sections. Time from audio with its recording for better timing.")
                    return
                }
                // Another version may have loaded while this one was heard (A4): the timing goes to the version
                // it was made for, never over another's.
                if q.timingSource == id || q.timingSource == nil {
                    q.timeline = r.cues; q.timelineFromMap = false; q.timingSource = id; if let l = r.loudness { q.loudness = l }
                    if self.mappedID == id { self.mappedID = nil }   // follow the new timing at once
                } else {
                    q.otherTimings[id] = StoredTiming(cues: r.cues, fromMap: false)
                }
                Store.shared.update(q)
                Live.shared.log("Churchfront Tracks: \(p.name) timed from its stems (\(r.heard) of \(r.worded) slides heard)")
            } catch { Live.shared.log("Churchfront Tracks: \(p.name)'s slides follow Churchfront Tracks' sections (\(error.localizedDescription))") }
        }
    }

    private func send(_ obj: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        PlaybackSync.shared.receive(d, from: nil)
    }
}
