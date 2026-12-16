import Foundation
import Network
import Observation

/// Churchfront Sync: slides that play along with a
/// playback app's tracks. The playback app tells us what song is cued, where
/// its playhead is and which section it has entered; we fire the slides.
///
/// Transport: newline-delimited JSON over TCP (we listen, and advertise
/// `_cfsync._tcp` over Bonjour), or one JSON object per UDP datagram to the
/// same port (broadcast works). We also look for apps advertising
/// `_cfplayback._tcp` and connect to them. The full protocol, for the
/// playback app's side, is in Docs/CHURCHFRONT SYNC.md.
///
/// How a song's slides follow:
/// - with a recorded timing (`Presentation.timeline`), the slide whose time
///   was last passed is shown as the playhead moves;
/// - otherwise each section fires its group's first slide, and a group with
///   several slides spreads them evenly across the section when its end is
///   known.
/// The operator can always take over: a slide clicked by hand stays until the
/// next cue point is crossed.
@MainActor
@Observable
final class PlaybackSync {
    static let shared = PlaybackSync()

    // What the playback app last told us.
    var peers: [String] = []                 // connected apps, by name
    var directors: [String] = []        // Churchfront Director feeds followed (DirectorFeed)
    var song: String?                        // its title
    var artist: String?
    var songKey: String?
    var bpm: Double?
    var playing = false
    var position: Double = 0                 // seconds into the song
    var section: String?
    var sectionStart: Double?
    var sectionEnd: Double?
    var presentationID: UUID?                // the song in our library, when found
    var lastHeard: Date?
    var status = "Off"
    /// The last messages heard, newest last, for checking a playback app's side.
    @ObservationIgnored var recent: [String] = []

    /// The song's sections from its map (or the section messages heard).
    var sections: [(name: String, start: Double, end: Double)] = []
    var length: Double?

    /// The section the playhead is in, and the one after it.
    var currentSection: String? {
        sections.last(where: { $0.start <= position + 0.05 })?.name ?? section
    }
    var nextSection: (name: String, start: Double)? {
        sections.first(where: { $0.start > position + 0.05 }).map { ($0.name, $0.start) }
            ?? sectionEnd.flatMap { end in end > position ? ("Next", end) : nil }
    }

    /// Record timing: slides fired while the track plays store their time.
    var recording = false

    @ObservationIgnored private var listener: NWListener?
    @ObservationIgnored private var udpSource: DispatchSourceRead?
    @ObservationIgnored private var browser: NWBrowser?
    @ObservationIgnored private var connections: [ObjectIdentifier: NWConnection] = [:]
    @ObservationIgnored private var names: [ObjectIdentifier: String] = [:]
    @ObservationIgnored private var outbound: Set<String> = []
    /// Connections whose messages are acted on and that get what's on screen: ones that came in past
    /// NetAccess, and ones we found by Bonjour once the address they reached passes NetAccess too.
    @ObservationIgnored private var trusted: Set<ObjectIdentifier> = []
    @ObservationIgnored private var lastAutoIndex: Int?
    @ObservationIgnored private var positionAt = Date()
    @ObservationIgnored private var tick: Timer?

    private var settings: ControlSettings { Store.shared.show.control }

    // MARK: Starting

    func start() {
        stop()
        guard settings.syncEnabled, let port = NWEndpoint.Port(rawValue: UInt16(clamping: settings.syncPort)) else { status = "Off"; return }
        do {
            let tcp = NWParameters.tcp
            tcp.allowLocalEndpointReuse = true
            let l = try NWListener(using: tcp, on: port)
            l.service = NWListener.Service(name: Host.current().localizedName ?? "Churchfront Screens", type: "_cfsync._tcp")
            l.newConnectionHandler = { [weak self] c in
                // Another computer only when the operator allowed control from other computers (NetAccess).
                guard NetAccess.allows(c.endpoint) else { c.cancel(); return }
                Task { @MainActor in self?.accept(c, name: nil, trusted: true) }
            }
            l.stateUpdateHandler = { [weak self] st in
                Task { @MainActor in
                    switch st {
                    case .ready: self?.status = "Listening on \(port.rawValue)"
                    case .failed(let e): self?.status = "Can't listen on \(port.rawValue): \(e.localizedDescription)"
                    default: break
                    }
                }
            }
            l.start(queue: .main)
            listener = l

            openUDP(port: port.rawValue)
        } catch {
            status = "Can't listen: \(error.localizedDescription)"
        }
        browse()
        DirectorFeed.shared.start()
        tick = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
            MainActor.assumeIsolated { PlaybackSync.shared.advanceClock() }
        }
    }

    func stop() {
        listener?.cancel(); listener = nil
        udpSource?.cancel(); udpSource = nil
        browser?.cancel(); browser = nil
        for c in connections.values { c.cancel() }
        connections = [:]; names = [:]; outbound = []; peers = []; trusted = []
        tick?.invalidate(); tick = nil
        DirectorFeed.shared.stop()
        status = "Off"
    }

    /// Apps that advertise themselves: we connect to them.
    private func browse() {
        let b = NWBrowser(for: .bonjour(type: "_cfplayback._tcp", domain: nil), using: .tcp)
        b.browseResultsChangedHandler = { [weak self] results, _ in
            Task { @MainActor in
                guard let self else { return }
                for r in results {
                    guard case .service(let name, _, _, _) = r.endpoint, !self.outbound.contains(name) else { continue }
                    self.outbound.insert(name)
                    self.accept(NWConnection(to: r.endpoint, using: .tcp), name: name, trusted: false)
                }
            }
        }
        b.start(queue: .main)
        browser = b
    }

    // MARK: Connections

    /// `trusted`: it came in through the listener, which already asked NetAccess. A connection we opened to a
    /// Bonjour service is judged once it's connected, by the address it reached: anyone on the network can
    /// advertise a playback service, so the name alone proves nothing.
    private func accept(_ c: NWConnection, name: String?, trusted: Bool) {
        // A playback app or two is normal; a flood of connections is not.
        guard connections.count < 32 else { c.cancel(); return }
        let id = ObjectIdentifier(c)
        connections[id] = c
        names[id] = name ?? Self.describe(c.endpoint)
        if trusted { self.trusted.insert(id) }
        c.stateUpdateHandler = { [weak self] st in
            Task { @MainActor in
                guard let self else { return }
                switch st {
                case .ready:
                    if !self.trusted.contains(id) {
                        guard NetAccess.allows(c) else {
                            Live.shared.log("Sync: didn't connect to \(self.names[id] ?? "a playback app"), control from other computers is off or it isn't listed")
                            c.cancel()
                            return
                        }
                        self.trusted.insert(id)
                    }
                    self.refreshPeers()
                    self.send(["v": 1, "type": "hello", "app": "CueScreens", "role": "slides"], on: c)
                case .failed, .cancelled:
                    self.connections[id] = nil
                    self.trusted.remove(id)
                    if let n = self.names.removeValue(forKey: id) { self.outbound.remove(n) }
                    self.refreshPeers()
                default: break
                }
            }
        }
        c.start(queue: .main)
        read(c, buffer: Data())
    }

    private func read(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, done, error in
            Task { @MainActor in
                guard let self else { return }
                var buf = buffer
                if let data { buf.append(data) }
                // Data can arrive before the ready handler has judged the connection; judge it here the same way.
                let id = ObjectIdentifier(c)
                if !self.trusted.contains(id), self.connections[id] != nil, NetAccess.allows(c) { self.trusted.insert(id) }
                let ok = self.trusted.contains(id)
                while let nl = buf.firstIndex(of: 0x0A) {
                    let line = buf[buf.startIndex..<nl]
                    buf.removeSubrange(buf.startIndex...nl)
                    if ok { self.receive(Data(line), from: c) }
                }
                if buf.count > NetAccess.maxMessageBytes { c.cancel(); return }
                if done || error != nil { c.cancel(); return }
                self.read(c, buffer: buf)
            }
        }
    }

    /// UDP on a plain socket: Network.framework hands over only the first
    /// datagram of each sender when they are broadcast, and a playback app
    /// sends every message from one socket.
    private func openUDP(port: UInt16) {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return }
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &on, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_BROADCAST, &on, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { close(fd); status += " (UDP \(port) is taken)"; return }
        let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        src.setEventHandler { [weak self] in
            var buf = [UInt8](repeating: 0, count: 65536)
            while true {
                var from = sockaddr_in()
                var len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, MSG_DONTWAIT, $0, &len) }
                }
                guard n > 0 else { break }
                // Same rule as every other way in: another computer only when the operator allowed it.
                var a = from.sin_addr
                var text = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                inet_ntop(AF_INET, &a, &text, socklen_t(INET_ADDRSTRLEN))
                guard NetAccess.allows(host: String(cString: text)) else { continue }
                let d = Data(buf[0..<n])
                MainActor.assumeIsolated { self?.receive(d, from: nil, overUDP: true) }
            }
        }
        src.setCancelHandler { close(fd) }
        src.resume()
        udpSource = src
    }

    /// Drops connections the access settings no longer allow (Setup changed them).
    func revalidate() {
        for (id, c) in connections where c.state == .ready && !NetAccess.allows(c) {
            trusted.remove(id)
            Live.shared.log("Sync: disconnected \(names[id] ?? "a playback app"), no longer allowed by the access settings")
            c.cancel()
        }
    }

    private func refreshPeers() {
        peers = connections.keys.compactMap { id in connections[id]?.state == .ready && trusted.contains(id) ? names[id] : nil }.sorted()
    }

    private func send(_ obj: [String: Any], on c: NWConnection) {
        guard var d = try? JSONSerialization.data(withJSONObject: obj) else { return }
        d.append(0x0A)
        c.send(content: d, completion: .contentProcessed { _ in })
    }

    /// Tells every connected app what is on screen, so a playback app can
    /// show it (and a second CueScreens can follow).
    private func broadcast(_ obj: [String: Any]) {
        for (id, c) in connections where c.state == .ready && trusted.contains(id) { send(obj, on: c) }
    }

    private static func describe(_ e: NWEndpoint) -> String {
        if case .hostPort(let h, _) = e { return "\(h)" }
        if case .service(let n, _, _, _) = e { return n }
        return "\(e)"
    }

    // MARK: Messages

    /// Message types refused over UDP.
    static let connectionOnly: Set<String> = ["cue", "command"]

    /// `overUDP` marks a datagram from the network, as opposed to a TCP connection or this app itself.
    func receive(_ data: Data, from c: NWConnection?, overUDP: Bool = false) {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = obj["type"] as? String else { return }
        // A UDP sender's address can be faked, so UDP carries only where the music is (song, section, position).
        // Anything that acts on the screens directly ("cue", "command") must come over a TCP connection.
        if overUDP, Self.connectionOnly.contains(type) {
            Live.shared.log("Churchfront Sync: ignored a \(type) message sent over UDP; it needs a TCP connection")
            return
        }
        lastHeard = Date()
        let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
        let from = c.map { Self.describe($0.endpoint) } ?? "udp"
        recent.append("\(f.string(from: Date())) \(from) \(type) \((obj["position"] ?? obj["name"] ?? obj["title"] ?? "") )")
        if recent.count > 20 { recent.removeFirst(recent.count - 20) }
        switch type {
        case "hello":
            if let c, let app = obj["app"] as? String { names[ObjectIdentifier(c)] = app; refreshPeers() }
        case "song":
            setSong(obj)
        case "transport":
            if obj["song"] != nil || obj["title"] != nil { setSong(obj, quiet: true) }
            let state = (obj["state"] as? String ?? "").lowercased()
            let wasPlaying = playing
            rate = Self.number(obj["rate"]) ?? 1      // song time per second (a tempo change in the playback app)
            playing = state == "playing"
            var jumped = false
            if let p = Self.number(obj["position"]) {
                // Where we thought the playhead was; far from it means a jump or a loop.
                let expected = position + (wasPlaying ? Date().timeIntervalSince(positionAt) * rate : 0)
                // Playing, a jump is over a second off; not playing, any move is the operator placing the playhead
                // (A3: a paused nudge under a second was not followed).
                jumped = abs(p - expected) > (wasPlaying ? 1.0 : 0.05)
                setPosition(p)
            }
            // A stopped transport often rewinds to 0:00; that is not a jump to follow.
            if state == "stopped" { jumped = false }
            // A new song loaded while nothing plays shows its opening (its blank intro, or its first words), so the
            // last song's words don't sit over it (A3 F2, F3).
            openingNewSong = false
            if pendingOpen, presentationID != nil || song != nil { jumped = true; pendingOpen = false; openingNewSong = true }
            if jumped { lastAutoIndex = nil }
            // Play takes the screen (Director owns the set): the slide due now goes up even if it was put up at load
            // and something else has been live since (Play over the countdown video did nothing until
            // Stop, because the song's first slide was remembered as shown). Mid-song, the operator's own choice
            // stands until the next slide is due.
            if playing && !wasPlaying { lastAutoIndex = nil; Live.shared.log("Playback: \(song ?? "song") playing"); openForOperator() }
            follow(force: jumped)
        case "section":
            if obj["song"] != nil || obj["title"] != nil { setSong(obj, quiet: true) }
            let name = (obj["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            section = name
            sectionStart = Self.number(obj["start"])
            sectionEnd = Self.number(obj["end"])
            if let s = sectionStart, Self.number(obj["position"]) == nil { setPosition(max(position, s)) }
            if let p = Self.number(obj["position"]) { setPosition(p) }
            // "fire": the sender knows only sections (the guide track, MIDI markers), so with no playhead
            // running the section's first slide goes up even in a timed song.
            enterSection(name, index: obj["index"] as? Int, force: (obj["fire"] as? Bool ?? false) && !playing)
        case "map":
            applyMap(obj)
        case "cue":
            // Direct control: a slide by presentation and number, or a group name.
            if let g = obj["group"] as? String { Live.shared.perform(.triggerGroup(name: g), source: "Playback") }
            else if let n = obj["slide"] as? Int, let pid = presentationID ?? match(obj["presentation"] as? String) {
                Live.shared.perform(.triggerSlide(presentation: pid, index: max(0, n - 1)), source: "Playback")
            }
        case "command":
            if let t = obj["text"] as? String { TextCommand.run(t, source: "Playback") }
        default:
            break
        }
    }

    private static func number(_ v: Any?) -> Double? {
        if let d = v as? Double { return d }
        if let i = v as? Int { return Double(i) }
        if let s = v as? String { return Double(s) }
        return nil
    }

    private func setSong(_ obj: [String: Any], quiet: Bool = false) {
        let title = (obj["title"] as? String) ?? (obj["song"] as? String) ?? ""
        guard !title.isEmpty else { return }
        // A sender that knows the library's song names it ("presentation_id": the guide and MIDI inputs).
        let named = (obj["presentation_id"] as? String).flatMap(UUID.init).flatMap { Store.shared.presentation($0)?.id }
        if title == song, let id = presentationID, Store.shared.presentation(id) != nil, named == nil || named == id { return }
        let changed = title != song
        song = title
        artist = obj["artist"] as? String ?? (changed ? nil : artist)
        songKey = obj["key"] as? String ?? (changed ? nil : songKey)
        bpm = Self.number(obj["bpm"]) ?? (changed ? nil : bpm)
        if changed { section = nil; sectionStart = nil; sectionEnd = nil; lastAutoIndex = nil; position = 0; sections = []; length = nil; clearedFor = nil; pendingOpen = true; earlyUntil = nil }
        if let l = Self.number(obj["length"]) { length = l }
        presentationID = named ?? match(title)
        if !quiet || changed {
            Live.shared.log(presentationID == nil ? "Playback: \(title) isn't in the library" : "Playback: cued \(title)")
        }
        // Open it for the operator now if nothing else is on screen; else
        // when its track starts, so cueing the next song mid-song doesn't
        // swap the operator's slides out from under them.
        let other = Live.shared.slide.map { $0.presentationID != presentationID } ?? false
        if !other { openForOperator() }
    }

    private func openForOperator() {
        guard settings.followPlayback, let pid = presentationID, UIState.shared.presentationID != pid else { return }
        let ui = UIState.shared
        ui.presentationID = pid
        if let pl = Store.shared.currentPlaylist,
           let i = Live.shared.itemIndex(of: pid, in: pl.id, near: nil) { ui.playlistID = pl.id; ui.itemIndex = i }
    }

    /// The library's copy of a song: the upcoming service first, then
    /// everything, by loose name ("Song Name (Live Version) [feat" is Song Name).
    func match(_ title: String?) -> UUID? {
        guard let title, !title.isEmpty else { return nil }
        if let u = DirectorFeed.shared.linked(forTitle: title) { return u }
        let store = Store.shared
        let want = ChordCharts.loose(title)
        let inService: [Presentation] = (store.currentPlaylist?.items ?? []).compactMap {
            if case .presentation(let id) = $0.kind { return store.presentation(id) } else { return nil }
        }
        for pool in [inService, store.presentations] {
            if let p = pool.first(where: { ChordCharts.loose($0.name) == want }) { return p.id }
        }
        // No prefix matches (A4: "I Know" would have shown "I Know A Name"): the screen and the service agree,
        // and a title that only starts the same is a different song.
        return nil
    }

    private func setPosition(_ p: Double) {
        position = p
        positionAt = Date()
    }

    /// Keeps the playhead moving between messages, so timed slides land on
    /// time even when the app reports a few times a second.
    private func advanceClock() {
        guard playing else { return }
        let now = Date()
        let dt = now.timeIntervalSince(positionAt)
        guard dt > 0, dt < 2 else { return }
        position += dt * rate
        positionAt = now
        follow()
    }

    // MARK: Following

    private var presentation: Presentation? { presentationID.flatMap { Store.shared.presentation($0) } }

    /// Timed slides: show the slide whose time was last passed.
    private func follow(force: Bool = false) {
        guard settings.followPlayback, playing || force, !recording else { return }
        // The song's presentation was deleted or replaced (an import over a song made from audio): find it again.
        if let id = presentationID, Store.shared.presentation(id) == nil, let s = song {
            presentationID = match(s); lastAutoIndex = nil
        }
        guard let p = presentation else { clearOtherSong(except: nil); return }
        let cues = p.timedOrder()
        if !cues.isEmpty {
            // Just jumped (a section key in Director) to the start of a section whose words are due within 2 s:
            // they go up now, not the last line of the section before, which nobody has just sung (A3 F4).
            // Only when the playhead landed on a section start (Director's section keys do): any other seek keeps
            // the slide due now (A6: a seek into Verse 1 put the Turnaround up while the verse was sung).
            if force, playing, sections.contains(where: { abs($0.start - position) < 0.3 }),
               let next = cues.first(where: { $0.time > position + 0.05 }), next.time - position < 2,
               p.ordered().indices.contains(next.index), p.ordered()[next.index].slideIndex == 0 {
                fire(next.index, in: p)
                earlyUntil = next.time                  // held until its own time, so the next tick doesn't put the line before back
                return
            }
            if let e = earlyUntil { if ahead + 0.05 < e && !force { return } else { earlyUntil = nil } }
            // Per song: words straight from the top when the singing starts after a short intro (8 s or
            // less, as in What a Beautiful Name) or the song opens on words; otherwise its blank intro until just
            // before the first line. Each song can say otherwise (introMode). While it plays, or as it is loaded.
            if Self.wordsFromTop(p, cues: cues), playing || openingNewSong,
               let fw = Self.firstWorded(p, cues: cues), ahead + 0.05 < fw.time {
                fire(fw.index, in: p)
                return
            }
            guard let due = cues.last(where: { $0.time <= ahead + 0.05 }) else {
                // Before the first timed slide: words come up just ahead of being sung, except in a
                // song with no blank slide to open on, whose first words are up from the top of the track. A song
                // that opens on a blank slide times it from 0, so this is reached only for a song that doesn't.
                // Only while it plays, or just loaded: a Stop that rewinds the same song clears the screen instead of
                // putting the opening verse back up (A6).
                if playing || openingNewSong, p.introMode != "blank", let first = cues.first, let opening = p.ordered().first, first.index == opening.index,
                   !opening.slide.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    fire(first.index, in: p)
                } else if let s = Live.shared.slide, s.presentationID == p.id, s.index != (cues.first?.index ?? -1) {
                    // A slide from later in this same song (another version of it, or the song started again from
                    // the top) comes down until the first one is due (A4).
                    if lastAutoIndex != -1 { lastAutoIndex = -1; Live.shared.perform(.clear(.slide), source: "Playback") }
                } else {
                    clearOtherSong(except: p.id)
                }
                return
            }
            fire(due.index, in: p)
            return
        }
        // Untimed and nothing to place it by: the last song's words come down (A6), and say so once, plainly
        // (A4: Oceans' slides never went up and nothing said why).
        if sections.isEmpty, section == nil { clearOtherSong(except: p.id) }
        if sections.isEmpty, section == nil, warnedUntimed != p.id {
            warnedUntimed = p.id
            Live.shared.log("Playback: \(p.name) has no timing and no sections in the playback app, so its slides won't follow. Mark its sections in Churchfront Tracks (Sections, Detect from guide), time it from its audio here, or click its slides.")
        }
        // Untimed: spread a section's slides across it.
        guard let name = section, let start = sectionStart, let end = sectionEnd, end > start,
              let first = sectionFirstIndex else { return }
        let o = p.ordered()
        let groupID = o[first].group.id
        var count = 0
        while first + count < o.count, o[first + count].group.id == groupID, o[first + count].slideIndex == count { count += 1 }
        guard count > 1, name == section else { return }
        let step = (end - start) / Double(count)
        let j = min(count - 1, max(0, Int((ahead - start) / step)))
        fire(first + j, in: p)
    }

    @ObservationIgnored private var sectionFirstIndex: Int?

    /// Where the slides are: the playhead plus the lead (slides came up about a second late). Words heard
    /// by speech recognition start a little after the singer does, and a slide needs to be up before the first word.
    private var ahead: Double { position + max(0, min(3, settings.slideLead)) }

    static let shortIntro = 8.0
    static func firstWorded(_ p: Presentation, cues: [(index: Int, time: Double)]) -> (index: Int, time: Double)? {
        let o = p.ordered()
        return cues.first { o.indices.contains($0.index) && !o[$0.index].slide.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    /// Whether this song's first words are up from the top of its track (see `follow`).
    static func wordsFromTop(_ p: Presentation, cues: [(index: Int, time: Double)]) -> Bool {
        switch p.introMode {
        case "words": return true
        case "blank": return false
        default:
            let opensOnWords = p.ordered().first.map { !$0.slide.plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? false
            return opensOnWords || (firstWorded(p, cues: cues).map { $0.time <= shortIntro } ?? false)
        }
    }
    @ObservationIgnored private var clearedFor: String?
    @ObservationIgnored private var rate = 1.0
    @ObservationIgnored private var pendingOpen = false
    @ObservationIgnored private var earlyUntil: Double?
    @ObservationIgnored private var warnedUntimed: UUID?
    @ObservationIgnored private var openingNewSong = false
    @ObservationIgnored private var loggedKeeps: UUID?

    /// A new song is playing and none of its words are due yet (its intro), or it has no slides here: the last
    /// song's words come down rather than stay up over it (the end of one song sat through the next
    /// song's intro). Once per song, and only another song's slide, so a sermon or announcement put up by the
    /// operator is left alone.
    private func clearOtherSong(except id: UUID?) {
        guard let s = Live.shared.slide, s.presentationID != id, clearedFor != song,
              Store.shared.presentation(s.presentationID)?.kind == .song else { return }
        clearedFor = song
        Live.shared.perform(.clear(.slide), source: "Playback")
    }

    private func enterSection(_ name: String, index: Int?, force: Bool = false) {
        guard let p = presentation else { return }
        let o = p.ordered()
        func base(_ s: String) -> String {
            s.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\s*\d+$"#, with: "", options: .regularExpression)
        }
        let starts = o.filter { $0.slideIndex == 0 }
        let exact = starts.filter { $0.group.name.caseInsensitiveCompare(name) == .orderedSame }
        let loose = starts.filter { base($0.group.name) == base(name) }
        let candidates = exact.isEmpty ? loose : exact
        guard !candidates.isEmpty else {
            Live.shared.log("Playback: \(p.name) has no \(name)")
            return
        }
        // The Nth time this section comes round, when the app numbers them;
        // else the next one after what's on screen.
        let current = Live.shared.slide?.presentationID == p.id ? (Live.shared.slide?.index ?? -1) : -1
        let pick: PlaySlide
        if let n = index, candidates.indices.contains(n) { pick = candidates[n] }
        else { pick = candidates.first(where: { $0.index > current }) ?? candidates[0] }
        sectionFirstIndex = pick.index
        guard settings.followPlayback, !recording, force || p.timedOrder().isEmpty else { return }
        if force { lastAutoIndex = nil }      // the same section called again (a repeated chorus) still goes up
        fire(pick.index, in: p)
    }

    private func fire(_ index: Int, in p: Presentation) {
        guard index != lastAutoIndex else { return }
        lastAutoIndex = index
        clearedFor = nil            // a slide put up here re-arms "the last song's words come down" (A4)
        if Live.shared.slide?.presentationID == p.id && Live.shared.slide?.index == index { return }
        Live.shared.perform(.triggerSlide(presentation: p.id, index: index), source: "Playback")
    }

    // MARK: Song maps

    /// A playback app's whole song: every section with its times, and the
    /// lyrics when it has them. From it each slide gets its time in the
    /// track, so the playhead alone decides the slide, wherever the operator
    /// jumps. A song the library lacks is built from the
    /// map's lyrics. A timing recorded by hand is never replaced.
    func applyMap(_ obj: [String: Any]) {
        setSong(obj, quiet: true)
        guard let title = song else { return }
        let length = Self.number(obj["length"])
        var sections: [(name: String, start: Double, end: Double?, slides: [String])] = []
        for sec in obj["sections"] as? [[String: Any]] ?? [] {
            guard let name = (sec["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty,
                  let start = Self.number(sec["start"]) else { continue }
            var slides = (sec["slides"] as? [String]) ?? []
            if slides.isEmpty, let lyrics = sec["lyrics"] as? String {
                slides = lyrics.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            sections.append((name, start, Self.number(sec["end"]), slides))
        }
        sections.sort { $0.start < $1.start }
        guard !sections.isEmpty else { return }
        for i in sections.indices where sections[i].end == nil {
            sections[i].end = i + 1 < sections.count ? sections[i + 1].start : (length ?? sections[i].start + 30)
        }
        self.sections = sections.map { ($0.name, $0.start, $0.end ?? $0.start) }
        if let length { self.length = length }

        var p: Presentation
        if let id = presentationID, let found = Store.shared.presentation(id) {
            p = found
        } else if sections.contains(where: { !$0.slides.isEmpty }) {
            p = Self.build(title: title, artist: obj["artist"] as? String, key: obj["key"] as? String, sections: sections)
            presentationID = p.id
            Live.shared.log("Playback: built \(title) from its lyrics")
        } else {
            return
        }
        guard p.timeline.isEmpty || p.timelineFromMap else {
            // Nothing to save: every save redraws all that shows the song (A3: 2.5 s stalls on each load,
            // since Director's every snapshot re-mapped and re-saved it).
            if loggedKeeps != p.id { loggedKeeps = p.id; Live.shared.log("Playback: \(p.name) keeps its recorded timing") }
            return
        }

        // Each section to the next matching group in play order (wrapping to
        // the first when the band repeats it more often than the slides do),
        // its slides spread across the section.
        let o = p.ordered()
        let starts = o.filter { $0.slideIndex == 0 }
        func base(_ s: String) -> String {
            s.lowercased().trimmingCharacters(in: .whitespaces).replacingOccurrences(of: #"\s*\d+$"#, with: "", options: .regularExpression)
        }
        var cues: [SlideCue] = []
        var after = -1
        var matched = 0
        // A section with no group here (a stray dynamics call such as "Breakdown") doesn't end the one before it:
        // that section runs on to the next section that has a group (A4: Verse 3 squeezed into 1.8 s).
        let hasGroup = sections.map { sec in starts.contains { $0.group.name.caseInsensitiveCompare(sec.name) == .orderedSame || base($0.group.name) == base(sec.name) } }
        for i in sections.indices where hasGroup[i] {
            if let j = sections.indices.first(where: { $0 > i && hasGroup[$0] }) { sections[i].end = sections[j].start }
            else { sections[i].end = length ?? sections.last?.end ?? sections[i].end }
        }
        for sec in sections {
            let exact = starts.filter { $0.group.name.caseInsensitiveCompare(sec.name) == .orderedSame }
            let candidates = exact.isEmpty ? starts.filter { base($0.group.name) == base(sec.name) } : exact
            guard let pick = candidates.first(where: { $0.index > after }) ?? candidates.first else { continue }
            after = pick.index
            matched += 1
            var count = 0
            while pick.index + count < o.count, o[pick.index + count].group.id == pick.group.id,
                  o[pick.index + count].slideIndex == count { count += 1 }
            let span = max(0.1, (sec.end ?? sec.start + 8) - sec.start) / Double(max(1, count))
            for j in 0..<max(1, count) {
                guard let (sid, occ) = p.occurrence(at: pick.index + j) else { continue }
                cues.append(SlideCue(slideID: sid, occurrence: occ, time: ((sec.start + Double(j) * span) * 100).rounded() / 100))
            }
        }
        guard cues != p.timeline || !p.timelineFromMap else { return }    // the same map again: nothing changed
        p.timeline = cues
        p.timelineFromMap = true
        Store.shared.update(p)
        lastAutoIndex = nil
        Live.shared.log("Playback: timed \(p.name) from its map, \(matched) of \(sections.count) sections, \(cues.count) slide times")
        // A map can arrive while the band finishes the last song: take the
        // screens only once this track plays.
        follow()
    }

    /// A song from a map's lyrics: a group per section name, slides from its
    /// lyrics, and an arrangement in the order the track plays them.
    static func build(title: String, artist: String?, key: String?,
                      sections: [(name: String, start: Double, end: Double?, slides: [String])]) -> Presentation {
        var p = Presentation(name: title, kind: .song)
        var groupFor: [String: UUID] = [:]
        var order: [UUID] = []
        for sec in sections {
            let k = sec.name.lowercased()
            if let id = groupFor[k] { order.append(id); continue }
            let slides = sec.slides.isEmpty ? [Slide.text("")] : sec.slides.map { Slide.text($0) }
            let g = SlideGroup(name: sec.name, color: SlideGroup.defaultColor(for: sec.name), slides: slides)
            p.groups.append(g)
            groupFor[k] = g.id
            order.append(g.id)
        }
        if order.count > p.groups.count {
            let a = Arrangement(name: "Track", groupIDs: order)
            p.arrangements = [a]
            p.arrangementID = a.id
        }
        p.playKey = nil
        p.key = nil
        if let k = key, !k.isEmpty { p.playKey = k }
        p.themeID = nil   // follows the Songs theme
        if let a = artist { p.ccli.author = a }
        Store.shared.update(p)
        return p
    }

    // MARK: Recording timing

    /// Called for every slide that goes live. While recording, a slide of the
    /// playing song stores the playhead's time.
    func slideWentLive(_ cue: Live.Cue) {
        if let p = Store.shared.presentation(cue.presentationID) {
            let o = p.ordered()
            if o.indices.contains(cue.index) {
                broadcast(["type": "slide", "presentation": p.name, "slide": cue.index + 1, "group": o[cue.index].group.name,
                           "text": o[cue.index].slide.plainText])
            }
        }
        guard recording, playing, cue.presentationID == presentationID, var p = presentation,
              let (sid, n) = p.occurrence(at: cue.index) else { return }
        p.timeline.removeAll { $0.slideID == sid && $0.occurrence == n }
        if p.timelineFromMap { p.timeline = []; p.timelineFromMap = false }   // recording replaces a map's timing
        p.timeline.append(SlideCue(slideID: sid, occurrence: n, time: (position * 100).rounded() / 100))
        Store.shared.update(p)
    }

    func clearTiming() {
        guard var p = presentation else { return }
        p.timeline = []
        p.timelineFromMap = false
        Store.shared.update(p)
        lastAutoIndex = nil
    }

    var timedSlides: Int { presentation?.timedOrder().count ?? 0 }
    var timedFromMap: Bool { presentation?.timelineFromMap ?? false }
}
