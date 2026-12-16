import Foundation
import AVFoundation
import Observation

/// What is on the screens right now, and every way of changing it.
/// Buttons, slides, macros, MIDI, RossTalk, TCP, UDP, OSC and HTTP all end in `perform`.
@MainActor
@Observable
final class Live {
    /// Stage layouts put up by a slide or a command, by stage screen; a look clears them.
    var stageLayouts: [UUID: UUID] = [:]
    static let shared = Live()

    struct Cue: Hashable, Codable {
        var presentationID: UUID
        var index: Int
        var playlistID: UUID? = nil
        var itemIndex: Int? = nil
    }

    struct LiveMessage: Hashable, Codable {
        var id: UUID
        var text: String
    }

    struct TimerRun: Hashable, Codable {
        var running = false
        var startedAt: Date? = nil
        var banked: Double = 0              // seconds counted before the last start
        var target: Date? = nil             // the service a next-service countdown counts to, picked when it starts
    }

    // Layers
    var slide: Cue? = nil {
        didSet {
            guard slide != oldValue else { return }
            // The slide that left, for the video outputs' build out.
            leftSlide = oldValue; leftSlideShownAt = slideShownAt; slideLeftAt = Date()
            slideShownAt = Date(); slideClicks = []
        }
    }
    @ObservationIgnored var leftSlide: Cue? = nil
    @ObservationIgnored var leftSlideShownAt = Date.distantPast
    @ObservationIgnored var slideLeftAt = Date.distantPast
    /// Next presses taken by the live slide's On Each Next builds, each with its time.
    var slideClicks: [Date] = []
    var announcement: Cue? = nil { didSet { if announcement != oldValue { announceShownAt = Date() } } }
    /// When each layer's slide went live, for text builds.
    @ObservationIgnored var slideShownAt = Date.distantPast
    @ObservationIgnored var announceShownAt = Date.distantPast
    var media: MediaRef? = nil
    var canvasMedia: [UUID: MediaRef] = [:] { didSet { if canvasMedia != oldValue { releaseUnusedCanvasPlayers() } } }      // each canvas's own media
    var audio: MediaRef? = nil
    var props: Set<UUID> = []
    @ObservationIgnored private var propShownAt: [UUID: Date] = [:]
    var message: LiveMessage? = nil
    var stageMessage: String? = nil
    var logo = false
    var lastMacroID: UUID? = nil          // the macro run last, outlined on its tile
    var momentID: UUID? = nil             // the last moment macro run, lit in Show mode

    /// How the last change on each layer goes in: set just before the
    /// layer changes, read by the screens and outputs as they draw it.
    var slideTransitionNow = Transition(kind: .dissolve, duration: 0.4)
    var mediaTransitionNow = Transition(kind: .dissolve, duration: 0.6)
    var announceTransitionNow = Transition(kind: .dissolve, duration: 0.4)

    // What the operator is looking at, so Next with nothing live starts it.
    var focusPresentationID: UUID? = nil
    var focusPlaylistID: UUID? = nil
    var focusItemIndex: Int? = nil

    var timers: [UUID: TimerRun] = [:]
    var now = Date()
    var showScreens = true
    var activity: [String] = []            // newest last, for the control log

    /// The media layer's front player (the deck alternates two).
    var player: AVPlayer { MediaDeck.shared.current.player }
    @ObservationIgnored let audioPlayer = AVPlayer()
    @ObservationIgnored private var slideAdvance: Timer?
    @ObservationIgnored private var announceAdvance: Timer?
    @ObservationIgnored private var clock: Timer?

    var store: Store { Store.shared }

    /// Each running timer's value at the last tick, to see it pass a cue's time.
    @ObservationIgnored private var lastTimerValues: [UUID: Double] = [:]

    private func runTimerCues() {
        for def in store.show.timers where !def.cues.isEmpty {
            guard timers[def.id]?.running == true else { lastTimerValues[def.id] = nil; continue }
            let v = timerValue(def, at: now)
            defer { lastTimerValues[def.id] = v }
            guard let was = lastTimerValues[def.id] else { continue }
            for cue in def.cues {
                let passed = def.kind == .elapsed ? (was < cue.at && v >= cue.at) : (was > cue.at && v <= cue.at)
                if passed { log("timer: \(def.name) at \(Live.format(seconds: cue.at))"); run(cue.actions) }
            }
        }
    }

    init() {
        // Common modes, so countdowns and the clock keep going while a menu is open.
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.now = Date(); self?.runTimerCues() }
        }
        RunLoop.main.add(t, forMode: .common)
        clock = t
        itemOrder = Self.itemOrder(of: store.show)
    }

    // MARK: Reading the live state

    func presentation(for cue: Cue?) -> Presentation? { store.presentation(cue?.presentationID) }

    func playSlide(_ cue: Cue?) -> PlaySlide? {
        guard let cue, let p = presentation(for: cue) else { return nil }
        let o = p.ordered()
        return o.indices.contains(cue.index) ? o[cue.index] : nil
    }

    var currentSlide: PlaySlide? { playSlide(slide) }

    /// How many Next presses a slide's On Each Next builds take: the most any of its text boxes needs.
    static func clickSteps(_ s: Slide, theme: Theme) -> Int {
        s.elements.filter { $0.kind == .text }.map { e -> Int in
            let st = e.textStyle(theme.text)
            guard let a = st.animation, a.start == .onClick else { return 0 }
            return a.steps(e.text)
        }.max() ?? 0
    }

    /// The slide Next would show, for stage displays.
    var nextSlide: PlaySlide? {
        guard let target = step(from: slide, by: 1, crossItems: true) else { return nil }
        return playSlide(target)
    }

    func timerValue(_ id: UUID?) -> Double {
        guard let id, let def = store.show.timers.first(where: { $0.id == id }) else { return 0 }
        return timerValue(def, at: now)
    }

    static func format(seconds: Double) -> String {
        let neg = seconds < 0
        let t = Int(abs(seconds).rounded(.down))
        let h = t / 3600, m = (t % 3600) / 60, s = t % 60
        let body = h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
        return neg ? "-" + body : body
    }

    // MARK: Doing things

    /// Where a presentation sits in a playlist: the remembered spot when it
    /// still holds that presentation, else its first appearance. A stale spot
    /// (the operator opened another song from the library or Ask) would
    /// otherwise fire whatever song sits there.
    func itemIndex(of pid: UUID, in playlist: UUID?, near hint: Int?) -> Int? {
        guard let pl = store.playlist(playlist) else { return nil }
        func holds(_ i: Int) -> Bool {
            if pl.items.indices.contains(i), case .presentation(let id) = pl.items[i].kind { return id == pid }
            return false
        }
        if let h = hint, holds(h) { return h }
        return pl.items.indices.first(where: holds)
    }

    func perform(_ action: Action, source: String = "operator") {
        log("\(source): \(action.title)")
        // Changes that don't come from a slide use the show's transitions.
        mediaTransitionNow = store.show.mediaTransition
        slideTransitionNow = presentation(for: slide)?.slideTransition ?? store.show.slideTransition
        switch action {
        case .next:
            // A slide with On Each Next builds takes a Next for each step before it moves on.
            if let ps = currentSlide, let p = presentation(for: slide), slideClicks.count < Self.clickSteps(ps.slide, theme: store.theme(for: p)) {
                slideClicks.append(Date())
            } else {
                go(by: 1)
            }
        case .previous: go(by: -1)
        case .nextItem: goItem(by: 1)
        case .previousItem: goItem(by: -1)
        case .triggerSlide(let pid, let i):
            let item = itemIndex(of: pid, in: focusPlaylistID, near: focusItemIndex)
            trigger(Cue(presentationID: pid, index: i, playlistID: item == nil ? nil : focusPlaylistID, itemIndex: item))
        case .triggerPlaylistItem(let plid, let item, let s):
            guard let pl = store.playlist(plid), pl.items.indices.contains(item),
                  case .presentation(let pid) = pl.items[item].kind else {
                if let pl = store.playlist(plid), pl.items.indices.contains(item), case .media(let m) = pl.items[item].kind {
                    playMedia(m)
                }
                return
            }
            applyArrangement(pl.items[item], to: pid)
            trigger(Cue(presentationID: pid, index: s, playlistID: plid, itemIndex: item))
        case .triggerGroup(let name):
            guard let cue = slide ?? focusCue(), let p = presentation(for: cue) else { return }
            let o = p.ordered()
            let from = slide?.index ?? -1
            // Exact name first ("Verse 2"), then the next group that starts
            // with it ("verse" finds the next verse).
            let exact: (PlaySlide) -> Bool = { $0.group.name.caseInsensitiveCompare(name) == .orderedSame }
            let prefix: (PlaySlide) -> Bool = { $0.group.name.lowercased().hasPrefix(name.lowercased()) }
            let firstOfGroup: (PlaySlide) -> Bool = { $0.slideIndex == 0 }
            let hit = o.first { $0.index > from && exact($0) && firstOfGroup($0) }
                ?? o.first { exact($0) && firstOfGroup($0) }
                ?? o.first { $0.index > from && prefix($0) && firstOfGroup($0) }
                ?? o.first { prefix($0) && firstOfGroup($0) }
            if let hit { trigger(Cue(presentationID: p.id, index: hit.index, playlistID: cue.playlistID, itemIndex: cue.itemIndex)) }
        case .clearAll:
            runGeneration += 1                  // macros and slide actions already running stop
            mediaTransitionNow = clearFade
            clearSlide(); clearAnnouncement(); stopMedia(); stopAudio()
            props = []; message = nil; logo = false; canvasMedia = [:]
            TestPatterns.shared.clear()
        case .clear(let layer):
            switch layer {
            case .slide: clearSlide()
            case .announcements: clearAnnouncement()
            case .media: mediaTransitionNow = clearFade; stopMedia(); canvasMedia = [:]     // the music keeps playing: Stop music is its own
            case .props: props = []
            case .messages: message = nil
            }
        case .clearToLogo:
            runGeneration += 1
            mediaTransitionNow = clearFade
            clearSlide(); clearAnnouncement(); stopMedia(); props = []; message = nil
            logo = store.show.logo != nil
        case .setLook(let id):
            // A look sets the stage layouts again: a slide's stage layout lasts until the next look.
            if store.look(id) != nil { store.withoutUndo { store.editShow { $0.lookID = id } }; stageLayouts = [:] }
        case .setStageLayout(let screen, let layout):
            guard store.show.stageLayouts.contains(where: { $0.id == layout }) else { break }
            for s in store.show.screens where s.role == .stage && (screen == nil || s.id == screen) { stageLayouts[s.id] = layout }
        case .macro(let id):
            if let m = store.show.macros.first(where: { $0.id == id }) { lastMacroID = id; if m.moment { momentID = id }; run(m.actions) }
        case .toggleProp(let id):
            if props.contains(id) { props.remove(id) } else {
                props.insert(id)
                if let secs = store.show.props.first(where: { $0.id == id })?.autoClear, secs > 0 {
                    let shown = Date()
                    propShownAt[id] = shown
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
                        // Only if it is still the same showing, not one put up again since.
                        if self.propShownAt[id] == shown { self.props.remove(id) }
                    }
                }
            }
        case .showMessage(let id, let values):
            if let def = store.show.messages.first(where: { $0.id == id }) {
                message = LiveMessage(id: id, text: def.render(values))
            }
        case .hideMessage: message = nil
        case .stageMessage(let s): stageMessage = s.isEmpty ? nil : s
        case .hideStageMessage: stageMessage = nil
        case .startTimer(let id):
            var r = timers[id] ?? TimerRun()
            if !r.running { r.running = true; r.startedAt = Date() }
            if r.target == nil { r.target = nextServiceTarget(id) }
            timers[id] = r
        case .stopTimer(let id):
            var r = timers[id] ?? TimerRun()
            if r.running, let s = r.startedAt { r.banked += Date().timeIntervalSince(s) }
            r.running = false; r.startedAt = nil
            timers[id] = r
        case .resetTimer(let id):
            let wasRunning = timers[id]?.running ?? false
            timers[id] = TimerRun(running: wasRunning, startedAt: wasRunning ? Date() : nil, banked: 0, target: wasRunning ? nextServiceTarget(id) : nil)
        case .playMedia(let m): playMedia(m)
        case .canvasMedia(let c, let m): playOnCanvas(c, m)
        case .spanCanvas(let c, let on):
            Store.shared.editShow { s in
                if let i = s.canvases.firstIndex(where: { $0.id == c }) { s.canvases[i].spans = on ?? !s.canvases[i].spans }
            }
            if let cv = Store.shared.canvas(c) { log("\(cv.name): " + (cv.spans ? "media across its screens" : "each screen its own media")) }
        case .pauseMedia: MediaDeck.shared.pause(); AudioDeck.shared.pause()
        case .resumeMedia:
            if media?.kind == .video { MediaDeck.shared.resume() }
            if audio != nil { AudioDeck.shared.resume() }
        case .playAudioPlaylist(let id): AudioDeck.shared.play(playlist: id)
        case .nextTrack: AudioDeck.shared.next()
        case .stopAudio: stopAudio()
        case .wait: break                       // only meaningful inside `run`
        case .showMode(let on):
            let ui = UIState.shared
            ui.showMode = on ?? !ui.showMode
            // Changing mode opens the slide grid on what is on air, the highlighted row, not the last one browsed
            // (Edit mode opened Build My Life while King of Kings was live).
            if let c = slide, !ui.editing, ui.presentationID != c.presentationID {
                ui.presentationID = c.presentationID
                if let pl = c.playlistID { ui.playlistID = pl; ui.itemIndex = c.itemIndex }
            }
        case .sendMIDI, .sendTCP, .sendUDP, .sendOSC, .sendRossTalk, .http:
            Outbound.shared.send(action)
        }
    }

    /// Runs actions in order; `.wait` pauses the rest. Clear all and Clear to
    /// logo stop every run already going (a macro still waiting would otherwise
    /// put things back up after the operator cleared the screens).
    func run(_ actions: [Action]) {
        var gen = runGeneration
        Task { @MainActor in
            for a in actions {
                guard gen == self.runGeneration else { return }
                if case .wait(let s) = a {
                    try? await Task.sleep(nanoseconds: UInt64(max(0, s) * 1_000_000_000))
                } else {
                    perform(a, source: "macro")
                    // A run that clears goes on with the rest of its own actions.
                    if a == .clearAll || a == .clearToLogo { gen = self.runGeneration }
                }
            }
        }
    }
    @ObservationIgnored private(set) var runGeneration = 0

    func log(_ s: String) {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        activity.append("\(f.string(from: Date()))  \(s)")
        if activity.count > 300 { activity.removeFirst(activity.count - 300) }
    }

    // MARK: Slides

    func trigger(_ cue: Cue) {
        guard let p = store.presentation(cue.presentationID) else { return }
        let o = p.ordered()
        guard o.indices.contains(cue.index) else { return }
        let ps = o[cue.index]
        mediaTransitionNow = ps.slide.mediaTransition ?? p.mediaTransition ?? store.show.mediaTransition
        logo = false
        if p.kind == .announcement {
            announceTransitionNow = ps.slide.transition ?? p.slideTransition ?? store.show.slideTransition
            announcement = cue
            if let m = ps.slide.media { announcementMedia = m }
            scheduleAdvance(ps.slide, announcements: true)
        } else {
            slideTransitionNow = ps.slide.transition ?? p.slideTransition ?? store.show.slideTransition
            // A slide of another kind takes the screens from the announcements, and the
            // announcement's card on the media layer leaves with it unless the new slide brings its own (test
            // report). An announcement fired after this one keeps the layer as before.
            if announcement != nil {
                let card = announcementMedia
                clearAnnouncement()
                if ps.slide.media == nil, let card, card.showsSame(as: media) {
                    mediaTransitionNow = ps.slide.transition ?? p.slideTransition ?? store.show.slideTransition
                    stopMedia()
                }
            }
            // The center follows the live presentation when the operator was
            // watching the live one (Next into the next service item, a remote,
            // a Stream Deck), but never while editing or looking at another.
            let ui = UIState.shared
            if !ui.editing, ui.presentationID != cue.presentationID,
               ui.presentationID == nil || ui.presentationID == slide?.presentationID {
                ui.presentationID = cue.presentationID
                if let pl = cue.playlistID { ui.playlistID = pl; ui.itemIndex = cue.itemIndex }
            }
            slide = cue
            focusPresentationID = cue.presentationID
            if let pl = cue.playlistID { focusPlaylistID = pl; focusItemIndex = cue.itemIndex }
            scheduleAdvance(ps.slide, announcements: false)
        }
        if let m = ps.slide.media { playMedia(m, transition: mediaTransitionNow) }
        if let a = ps.slide.audio, !a.showsSame(as: AudioDeck.shared.playing) { playMedia(a) }
        if !ps.slide.actions.isEmpty { run(ps.slide.actions) }
        PlaybackSync.shared.slideWentLive(cue)
    }

    private func focusCue() -> Cue? {
        guard let pid = focusPresentationID else { return nil }
        return Cue(presentationID: pid, index: 0, playlistID: focusPlaylistID, itemIndex: focusItemIndex)
    }

    private func go(by delta: Int) {
        guard slide != nil else {
            // Nothing live: Next starts what the operator has selected.
            if delta > 0, var c = focusCue() {
                c.index = firstEnabled(in: c.presentationID, from: 0, dir: 1) ?? 0
                trigger(c)
            }
            return
        }
        if let target = step(from: slide, by: delta, crossItems: true) { trigger(target) }
    }

    /// The cue `delta` slides away, skipping disabled slides, looping or
    /// moving into the next playlist item at the ends.
    func step(from cue: Cue?, by delta: Int, crossItems: Bool) -> Cue? {
        guard let cue, let p = store.presentation(cue.presentationID) else { return nil }
        let o = p.ordered()
        var i = cue.index + delta
        while o.indices.contains(i) && !o[i].slide.enabled { i += delta }
        if o.indices.contains(i) { var c = cue; c.index = i; return c }
        if p.loops, delta > 0, let first = firstEnabled(in: p.id, from: 0, dir: 1) {
            var c = cue; c.index = first; return c
        }
        guard crossItems, let plid = cue.playlistID, let item = cue.itemIndex else { return nil }
        return neighbourItem(playlist: plid, from: item, dir: delta > 0 ? 1 : -1, atEnd: delta < 0)
    }

    private func neighbourItem(playlist plid: UUID, from item: Int, dir: Int, atEnd: Bool) -> Cue? {
        guard let pl = store.playlist(plid) else { return nil }
        var j = item + dir
        while pl.items.indices.contains(j) {
            if case .presentation(let pid) = pl.items[j].kind, let p = store.presentation(pid), p.kind != .announcement {
                let count = p.ordered().count
                if count > 0 {
                    let start = atEnd ? (firstEnabled(in: pid, from: count - 1, dir: -1) ?? count - 1)
                                      : (firstEnabled(in: pid, from: 0, dir: 1) ?? 0)
                    return Cue(presentationID: pid, index: start, playlistID: plid, itemIndex: j)
                }
            }
            j += dir
        }
        return nil
    }

    private func goItem(by dir: Int) {
        let base = slide ?? focusCue()
        guard let plid = base?.playlistID ?? focusPlaylistID else { return }
        let from = base?.itemIndex ?? (dir > 0 ? -1 : (store.playlist(plid)?.items.count ?? 0))
        if let c = neighbourItem(playlist: plid, from: from, dir: dir, atEnd: false) { trigger(c) }
    }

    private func firstEnabled(in pid: UUID, from: Int, dir: Int) -> Int? {
        guard let p = store.presentation(pid) else { return nil }
        let o = p.ordered()
        var i = from
        while o.indices.contains(i) {
            if o[i].slide.enabled { return i }
            i += dir
        }
        return nil
    }

    private func applyArrangement(_ item: PlaylistItem, to pid: UUID) {
        guard let aid = item.arrangementID, var p = store.presentation(pid), p.arrangementID != aid else { return }
        p.arrangementID = aid
        store.withoutUndo { store.update(p) }
    }

    private func scheduleAdvance(_ s: Slide, announcements: Bool) {
        let t = Timer(timeInterval: max(0.5, s.autoAdvance ?? 0), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if announcements {
                    if let next = self.step(from: self.announcement, by: 1, crossItems: false) { self.trigger(next) }
                } else {
                    self.go(by: 1)
                }
            }
        }
        // Common modes, so the announcements keep moving while a menu is open.
        if s.autoAdvance != nil { RunLoop.main.add(t, forMode: .common) }
        if announcements { announceAdvance?.invalidate(); announceAdvance = s.autoAdvance == nil ? nil : t }
        else { slideAdvance?.invalidate(); slideAdvance = s.autoAdvance == nil ? nil : t }
        if s.autoAdvance == nil { t.invalidate() }
    }

    private func clearSlide() { slide = nil; slideAdvance?.invalidate() }
    private func clearAnnouncement() { announcement = nil; announcementMedia = nil; announceAdvance?.invalidate() }
    /// The picture the live announcement put on the media layer, which leaves with it.
    @ObservationIgnored private var announcementMedia: MediaRef? = nil

    // MARK: Media

    /// Puts `m` on the media layer (or plays it, for audio). The same file
    /// already showing, with the same adjustments, keeps playing instead of
    /// starting over, so a background shared by a run of slides is seamless.
    func playMedia(_ m: MediaRef, transition: Transition? = nil) {
        if let transition { mediaTransitionNow = transition }
        let overlap = mediaOverlap
        if m.kind != .audio, m.showsSame(as: media) {
            if m.kind == .video { MediaDeck.shared.keep(media!) }
            return
        }
        let was = media
        switch m.kind {
        case .audio:
            audio = m
            AudioDeck.shared.play(m)
            return
        case .video:
            MediaDeck.shared.start(m, overlap: overlap) { [weak self] ended in
                guard let self, self.media?.id == ended.id else { return }
                self.mediaTransitionNow = self.store.show.mediaTransition
                self.stopMedia()
            }
            media = m
        case .image, .color:
            if was?.kind == .video { MediaDeck.shared.stop(after: overlap) }
            media = m
        case .camera:
            if was?.kind == .video { MediaDeck.shared.stop(after: overlap) }
            media = m
            CameraFeed.shared.start(m)
        case .ndi:
            if was?.kind == .video { MediaDeck.shared.stop(after: overlap) }
            media = m
            NDIFeed.shared.start(m)
        case .window:
            if was?.kind == .video { MediaDeck.shared.stop(after: overlap) }
            media = m
            WindowFeed.shared.start(m)
        }
        // The old camera or NDI source keeps running until the new picture has come in over it.
        if was?.kind == .camera, m.kind != .camera { later(overlap) { if self.media?.kind != .camera { CameraFeed.shared.stop() } } }
        if was?.kind == .ndi, m.kind != .ndi { later(overlap) { if self.media?.kind != .ndi { NDIFeed.shared.stop() } } }
        if was?.kind == .window, !m.showsSame(as: was) { later(overlap) { if self.media?.kind != .window { WindowFeed.shared.stop() } } }
    }

    /// How long the old media keeps running under the new: the longest media fade any screen uses.
    var mediaOverlap: Double {
        let own = store.show.screens.filter { $0.enabled }.compactMap { $0.mediaTransition?.seconds }.max() ?? 0
        return max(mediaTransitionNow.seconds, own)
    }

    func stopMedia() {
        let overlap = mediaOverlap
        let was = media
        media = nil
        if was?.kind == .video { MediaDeck.shared.stop(after: overlap) }
        if was?.kind == .camera { later(overlap) { if self.media?.kind != .camera { CameraFeed.shared.stop() } } }
        if was?.kind == .ndi { later(overlap) { if self.media?.kind != .ndi { NDIFeed.shared.stop() } } }
        if was?.kind == .window { later(overlap) { if self.media?.kind != .window { WindowFeed.shared.stop() } } }
    }

    /// Clearing media always fades it out (a dissolve, as long as the show's
    /// media transition, at least half a second), whatever brings media in.
    var clearFade: Transition {
        let t = store.show.mediaTransition
        return Transition(kind: .dissolve, duration: max(0.5, t.kind == .cut ? 0.6 : t.seconds))
    }

    private func later(_ seconds: Double, _ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.15) { MainActor.assumeIsolated { body() } }
    }

    func stopAudio() {
        if AudioDeck.shared.playing != nil { AudioDeck.shared.stop() }
        audio = nil
    }

    /// Seconds left in the playing video, for stage displays.
    var videoRemaining: Double? {
        guard media?.kind == .video, let item = player.currentItem else { return nil }
        let d = item.duration.seconds, t = player.currentTime().seconds
        guard d.isFinite, t.isFinite else { return nil }
        _ = now
        return max(0, d - t)
    }

    // MARK: Keeping cues on their slide and playlist item when things are edited

    /// A cue holds a play order index. When the live presentation changes (a slide
    /// pasted, duplicated or deleted, a group moved, the arrangement changed, a
    /// Director sync), the live slide is found again by its id and occurrence, so
    /// the screens stay on the same words. When that slide is gone the index is
    /// kept, clamped to the presentation's length: the screens show the slide now
    /// in its place rather than going blank in the middle of a song.
    func presentationChanged(from old: Presentation, to new: Presentation) {
        guard old.id == new.id else { return }
        func remap(_ cue: Cue?) -> Cue? {
            guard var c = cue, c.presentationID == new.id else { return cue }
            let o = new.ordered()
            if let (sid, occ) = old.occurrence(at: c.index) {
                let hits = o.filter { $0.slide.id == sid }.map(\.index)
                if hits.indices.contains(occ) { c.index = hits[occ]; return c }
                if let first = hits.first { c.index = first; return c }
            }
            if !o.isEmpty { c.index = min(max(0, c.index), o.count - 1) }
            return c
        }
        if let c = remap(slide), c != slide {
            let shown = slideShownAt                 // the same words: no build again
            slide = c
            slideShownAt = shown
        }
        if let c = remap(announcement), c != announcement {
            let shown = announceShownAt
            announcement = c
            announceShownAt = shown
        }
    }

    /// Each playlist's item ids in order, as of the last change, so an index can
    /// be followed to its item when a playlist is reordered.
    @ObservationIgnored private var itemOrder: [UUID: [UUID]] = [:]
    private static func itemOrder(of show: ShowConfig) -> [UUID: [UUID]] {
        Dictionary(show.playlists.map { ($0.id, $0.items.map(\.id)) }, uniquingKeysWith: { a, _ in a })
    }

    /// After any change to the show: playlist item indexes (the live cues, the
    /// operator's focus, the open item) follow their item by id. An item that is
    /// gone falls back to the presentation's first appearance in the playlist.
    func playlistsChanged() {
        let now = Self.itemOrder(of: store.show)
        defer { itemOrder = now }
        guard now != itemOrder else { return }
        func fix(_ pl: UUID?, _ index: Int?, presentation pid: UUID?) -> Int? {
            guard let pl, let index, let old = itemOrder[pl], old.indices.contains(index), let new = now[pl] else { return index }
            if let j = new.firstIndex(of: old[index]) { return j }
            if let pid, let j = itemIndex(of: pid, in: pl, near: nil) { return j }
            return new.isEmpty ? nil : min(index, new.count - 1)
        }
        if var c = slide, c.itemIndex != nil {
            c.itemIndex = fix(c.playlistID, c.itemIndex, presentation: c.presentationID)
            if c != slide { let shown = slideShownAt; slide = c; slideShownAt = shown }
        }
        if var c = announcement, c.itemIndex != nil {
            c.itemIndex = fix(c.playlistID, c.itemIndex, presentation: c.presentationID)
            if c != announcement { let shown = announceShownAt; announcement = c; announceShownAt = shown }
        }
        let ui = UIState.shared
        let uiIndex = fix(ui.playlistID, ui.itemIndex, presentation: ui.presentationID)
        let focus = fix(focusPlaylistID, focusItemIndex, presentation: focusPresentationID)
        if uiIndex != ui.itemIndex { ui.itemIndex = uiIndex }      // sets the focus too
        if focus != focusItemIndex { focusItemIndex = focus }
    }
}
