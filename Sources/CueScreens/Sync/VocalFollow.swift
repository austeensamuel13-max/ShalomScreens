import Foundation
import Observation

/// Follow the singer. CueScreens hears an isolated vocal mic (Apple's on-device speech recognition, nothing
/// leaves the Mac) and moves a song's slides as it is sung:
/// - it locks on once it hears the first few words of the slide that is up;
/// - locked, it puts up the next slide when the singer reaches the second (setting: or third) to last word of
///   this one, so the next words are already up when they're sung;
/// - when the next slide is blank or instrumental it holds this one until the singing stops (the last words
///   heard and the mic quiet), then goes to the blank;
/// - from a blank, it puts up the next sung slide when its first words are heard;
/// - when the singer is somewhere else (a repeat, a skipped verse) it re-locks to the slide being sung, ahead
///   of where it is; it never goes back, and the operator's click always wins.
/// `VocalFollower` is the rule, with no audio; `VocalFollow` is the live input.
struct VocalFollower {
    /// The words of each slide in play order, normalised; empty is a blank or instrumental slide.
    var slides: [[String]]
    var index: Int
    var flipWords = 2
    /// Seconds of quiet after the last words before a blank goes up.
    var hold = 1.5
    private(set) var locked = false
    private(set) var progress = 0
    private(set) var lastWordAt: Double = -1e9
    /// The singer's pace, seconds a word (0: don't predict). Locked on a slide, with its words known, the
    /// follower doesn't wait to hear the flip word: from the last word it placed and the pace it knows where the
    /// singer is now, and flips when that reaches the flip word, since the app already knows all the
    /// song's words.
    var pace: Double = 0
    /// At most this many words are guessed past the last one placed; after that long with nothing placed, the
    /// singer has paused or is holding a note, and it waits for words again.
    var predictWords = 2
    /// When (in the input's time, when it was sung) the last word placed on this slide was.
    private(set) var lastMatchAt: Double = -1e9
    private var recent: [String] = []
    private var pendingStart = 0          // on a blank: words of the next sung slide heard from its start

    init(slides: [[String]], index: Int, flipWords: Int = 2) {
        self.slides = slides; self.index = index; self.flipWords = max(1, flipWords)
    }

    enum Move: Equatable { case none, go(Int) }

    /// Found by its words (no song was up): locked, part way through this slide.
    mutating func found(at i: Int, progress p: Int) { index = i; progress = p; locked = true; pendingStart = 0; lastMatchAt = -1e9 }

    /// The operator (or anything else) put up another slide: follow from there, still locked if it was.
    mutating func moved(to i: Int) {
        guard i != index else { return }
        index = i; progress = 0; pendingStart = 0; lastMatchAt = -1e9; recent = []; farCandidate = nil
    }

    private var words: [String] { slides.indices.contains(index) ? slides[index] : [] }
    private func nextSung(after i: Int) -> Int? { slides.indices.dropFirst(i + 1).first { !slides[$0].isEmpty } }

    /// One word heard, at `t` seconds of the input (tests, and settled words with no quick guesses): it joins the
    /// last few words heard and they are placed together. Returns a slide to put up, if any.
    mutating func heard(_ raw: String, at t: Double) -> Move {
        guard let w = Self.normalise(raw).first else { return .none }
        recent.append(w); if recent.count > Self.tailWords { recent.removeFirst() }
        return place(recent, at: t)
    }

    // Placing the last words heard in the lyrics, as voice-following teleprompters do (ScriptFollower,
    // VoicePrompter), after an earlier version jumped around. The last few words heard are lined up
    // together against the song's words around where the singer is, so the recogniser revising its guess ("he"
    // then "hes never") can't push it on twice. It only moves forward; the nearer of two places wins (a repeated
    // chorus); the further it would move, the more words must agree.
    static let tailWords = 8
    static let lookBack = 3, lookAhead = 40
    /// Words that never move it on their own.
    static let fillers: Set<String> = ["the", "a", "an", "and", "to", "of", "oh", "um", "uh", "yeah", "ooh", "whoa"]

    /// The song's sung words in play order, with their slide and place on it; and each slide's first word in it.
    private var flat: [(slide: Int, k: Int, word: String)] = []
    private var slideStart: [Int?] = []
    /// A long move waits for a second update that carries on from it.
    private var farCandidate: Int?

    private mutating func buildFlat() {
        guard flat.isEmpty, slideStart.isEmpty else { return }
        slideStart = slides.map { _ in nil }
        for (i, ws) in slides.enumerated() where !ws.isEmpty {
            slideStart[i] = flat.count
            for (k, w) in ws.enumerated() { flat.append((i, k, w)) }
        }
    }

    /// The song word the singer sings next.
    private var cursor: Int {
        if slideStart.indices.contains(index), let s = slideStart[index] { return s + progress }
        return nextSung(after: index).flatMap { slideStart[$0] } ?? flat.count
    }

    /// The last words heard (newest last), placed together. Returns a slide to put up, if any.
    mutating func place(_ heardTail: [String], at t: Double) -> Move {
        buildFlat()
        let tail = Array(heardTail.suffix(Self.tailWords))
        guard !tail.isEmpty, !flat.isEmpty else { return .none }
        lastWordAt = t
        let c = cursor
        let lo = max(0, c - Self.lookBack), hi = min(flat.count - 1, c + Self.lookAhead)
        guard lo <= hi else { return .none }
        // The newest word anchors the place; when it is a filler ("the"), the word before it (only then, so
        // a newest word that isn't ahead, "now" after "fail", can't be skipped to place "fail" ahead).
        let anchors = Self.fillers.contains(tail[tail.count - 1]) && tail.count > 1 ? [tail.count - 2] : [tail.count - 1]
        var best: (e: Int, score: Int, matched: Int)?
        for a in anchors {
            let before = Array(tail[..<a])
            // How well these words fit where the singer has already been. Late words (the recogniser's
            // settled words for the line before: "why would he fail" placed on the refrain ahead, which
            // also has "he ... fail") fit there better, and don't move it.
            var behind = 0
            for e in max(0, c - 12)..<max(0, c) where Self.same(tail[a], flat[e].word) {
                behind = max(behind, Self.lcs(before, Array(flat[max(0, e - 11)..<e].map(\.word))) + 1)
            }
            for e in lo...hi where Self.same(tail[a], flat[e].word) {
                let moveBy = e - (c - 1)                       // words past the last one placed
                guard moveBy > 0 else { continue }             // already placed: a revision or a repeat
                let span = Array(flat[max(0, e - 11)..<e].map(\.word))
                let m = Self.lcs(before, span) + 1
                var need = moveBy <= 2 ? 1 : (moveBy <= 12 ? 2 : 3)
                // A short common word ("he", "me", "is") is in every line: on its own it moves nothing.
                if tail[a].count < 4 { need = max(need, 2) }
                guard m >= need, m > behind else { continue }
                // Not yet locked on, or out of a blank (an interlude's bleed): two words of that slide itself;
                // words from before the interlude don't say the singer has started again.
                if !locked || words.isEmpty {
                    let own = Array(flat[(e - flat[e].k)..<e].map(\.word))
                    guard Self.lcs(before, own) + 1 >= min(2, slides[flat[e].slide].count) else { continue }
                }
                if moveBy > 12 {
                    // A long move: only on a second update that carries on from the first.
                    guard let f = farCandidate, e > f, e - f <= 4 else { farCandidate = e; continue }
                }
                // More words in agreement wins; then the nearer place.
                if best == nil || m > best!.matched || (m == best!.matched && e < best!.e) { best = (e, m, m) }
            }
            if best != nil { break }
        }
        guard let b = best else { return .none }
        if b.e - (c - 1) <= 12 { farCandidate = nil }
        let spot = flat[b.e]
        lastMatchAt = t
        var move = Move.none
        if spot.slide != index {
            index = spot.slide; pendingStart = 0
            move = .go(spot.slide)
        }
        progress = spot.k + 1
        locked = true
        // At the flip word of a slide whose next slide is sung: the next one.
        let here = words
        if let j = slides.indices.contains(index + 1) ? index + 1 : nil, !slides[j].isEmpty,
           progress >= max(1, here.count - (flipWords - 1)) {
            return go(j, progress: 0, lock: true)
        }
        if case .go = move { lastMatchAt = t }
        return move
    }

    /// How many of `a` appear in `b` in the same order (longest common subsequence, with near misses).
    static func lcs(_ a: [String], _ b: [String]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = [Int](repeating: 0, count: b.count + 1)
        for x in a {
            var cur = [Int](repeating: 0, count: b.count + 1)
            for (j, y) in b.enumerated() { cur[j + 1] = same(x, y) ? prev[j] + 1 : max(prev[j + 1], cur[j]) }
            prev = cur
        }
        return prev[b.count]
    }

    /// Time passing: a slide before a blank goes to the blank once its last words are sung and the singer
    /// has stopped (`quiet`: the mic below the threshold), or after a long hold with no words at all.
    mutating func tick(now: Double, quiet: Bool) -> Move {
        let here = words
        // Locked, two words or more into this slide and the next one sung: where the singer must be by now.
        if pace > 0, locked, !here.isEmpty, progress >= min(2, here.count),
           slides.indices.contains(index + 1), !slides[index + 1].isEmpty {
            let since = now - lastMatchAt
            if since >= 0, since <= Double(predictWords) * pace + 0.5 {
                let at = Double(progress) + min(Double(predictWords), since / pace)
                if at >= Double(max(1, here.count - (flipWords - 1))) { return go(index + 1, progress: 0, lock: true) }
            }
            return .none
        }
        guard locked, !here.isEmpty, slides.indices.contains(index + 1), slides[index + 1].isEmpty else { return .none }
        guard progress >= max(1, here.count - 1) else { return .none }
        let since = now - lastWordAt
        if (quiet && since >= hold) || since >= hold + 4.5 { return go(index + 1, progress: 0, lock: true) }
        return .none
    }

    private mutating func go(_ j: Int, progress p: Int, lock: Bool) -> Move {
        index = j; progress = p; pendingStart = 0; locked = locked || lock; lastMatchAt = -1e9
        return .go(j)
    }

    // MARK: Words

    /// Lower case words, without punctuation or curly quotes ("He's" and "hes" alike).
    static func normalise(_ text: String) -> [String] {
        var t = text.lowercased()
        // Any apostrophe ("won't", "won’t", "wonʼt") joins its word (one style split "won't" into "won t").
        for q in ["\u{2019}", "'", "\u{2018}", "\u{02BC}", "\u{2032}", "`", "\u{00B4}"] { t = t.replacingOccurrences(of: q, with: "") }
        return t.components(separatedBy: CharacterSet.alphanumerics.inverted)
            // A single letter is a cut-off guess ("f" for "fail"), except "a" and "i".
            .filter { !$0.isEmpty && ($0.count > 1 || $0 == "a" || $0 == "i") }
    }

    /// Heard and sung words that are the same, allowing a recogniser's near miss on longer words.
    static func same(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        // A contraction heard without its ending ("won" for "won't", "can" for "can't", "don" for "don't").
        if a.count >= 3, b.count == a.count + 1, b.hasPrefix(a), b.hasSuffix("t") { return true }
        if b.count >= 3, a.count == b.count + 1, a.hasPrefix(b), a.hasSuffix("t") { return true }
        // Short words must match exactly ("rock" is not "rack"); longer ones may be a letter or two off.
        guard min(a.count, b.count) >= 5 else { return false }
        if a.hasPrefix(b) || b.hasPrefix(a) { return true }
        return distance(a, b) <= (max(a.count, b.count) >= 8 ? 2 : 1)
    }

    private static func distance(_ a: String, _ b: String) -> Int {
        let x = Array(a), y = Array(b)
        var row = Array(0...y.count)
        for i in 1...x.count {
            var prev = row[0]; row[0] = i
            for j in 1...y.count {
                let cur = row[j]
                row[j] = min(row[j] + 1, row[j - 1] + 1, prev + (x[i - 1] == y[j - 1] ? 0 : 1))
                prev = cur
            }
        }
        return row[y.count]
    }
}

/// The live vocal follower: hears the chosen input and channel, and moves the live song's slides.
@MainActor
@Observable
final class VocalFollow {
    static let shared = VocalFollow()

    var status = "Off"
    var running = false
    /// What it has heard lately, newest last, for the Settings card.
    var heardWords: [String] = []
    /// Where it is: "Song Name · slide 4 · 3 of 7 words · locked".
    var state = ""
    var lastMove = ""
    /// How far behind the singer the recogniser runs, and the words that buys back.
    var latency: Double = 0
    var wordGap: Double = 0.45
    var leadWords = 0

    @ObservationIgnored private var hearing: AnyObject?
    @ObservationIgnored private var follower: VocalFollower?
    @ObservationIgnored private var followingID: UUID?
    @ObservationIgnored private var expected: Int?
    @ObservationIgnored private var consumedEnd: Double = -1
    @ObservationIgnored private var tail: [String] = []           // the last words heard, for finding the song
    @ObservationIgnored private var lags: [Double] = []
    @ObservationIgnored private var gaps: [Double] = []
    @ObservationIgnored private var lastStart: Double?
    /// How many words of the recogniser's current quick guess have gone to the follower, the last of them
    /// (a guess may still finish its last word: "fait" then "faith"), and whether any went since the last settled words.
    @ObservationIgnored private var guess: [String] = []          // the current quick guess
    @ObservationIgnored private var settled: [String] = []        // the last settled words
    @ObservationIgnored private var guessedSinceFinal = false
    @ObservationIgnored private var foundProgress: (UUID, Int, Int)?   // presentation, slide, words: set once the found slide is up
    @ObservationIgnored private var tick: Timer?
    @ObservationIgnored private var runningWith: String?
    @ObservationIgnored private var lastLoud = Date.distantPast
    @ObservationIgnored nonisolated(unsafe) private static var level: Float = 0

    private var settings: ControlSettings { Store.shared.show.control }
    private var signature: String { "\(settings.vocalEnabled) \(settings.vocalDevice) \(settings.vocalChannel)" }

    func apply() {
        if !settings.vocalEnabled { if running || runningWith != nil { stop() }; return }
        if running, runningWith == signature { follower?.flipWords = settings.vocalFlipWords; return }
        stop()
        start()
    }

    private func start() {
        runningWith = signature
        guard #available(macOS 26, *) else { status = "Needs macOS 26 (Apple's on-device speech recognition)"; return }
        let h = GuideHearing()
        h.contextWords = []
        h.metersGuide = false
        h.onLevel = { pk in VocalFollow.level = max(VocalFollow.level, pk); InputMeter.vocal.add(peak: pk) }
        hearing = h
        status = "Getting speech recognition ready"
        let device = settings.vocalDevice, channel = settings.vocalChannel
        Task { @MainActor in
            do {
                h.onGuess = { text, end in
                    let now = h.heardSeconds
                    onMain { VocalFollow.shared.guessed(text, audioEnd: end, now: now) }
                }
                try await h.start { words, final in
                    let now = h.heardSeconds
                    onMain { VocalFollow.shared.heard(words, final: final, now: now) }
                }
                try h.startInput(deviceUID: device, channel: channel)
                guard self.hearing === h else { await h.cancel(); return }
                self.running = true
                let name = device.isEmpty ? "the default input" : (AudioInputs.inputs().first { $0.uid == device }?.name ?? "the chosen input")
                self.status = "Listening to \(name), " + (channel == 0 ? "all channels" : "channel \(channel)")
                Live.shared.log("Singer: \(self.status.prefix(1).lowercased() + self.status.dropFirst())")
                self.tick = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                    MainActor.assumeIsolated { VocalFollow.shared.check() }
                }
            } catch {
                self.status = "Can't hear the singer: \(error.localizedDescription)"
                Live.shared.log("Singer: \(self.status)")
                await h.cancel()
                if self.hearing === h { self.hearing = nil }
            }
        }
    }

    func stop() {
        tick?.invalidate(); tick = nil
        if #available(macOS 26, *), let h = hearing as? GuideHearing { Task { await h.cancel() } }
        hearing = nil; follower = nil; followingID = nil; running = false; runningWith = nil
        status = "Off"; state = ""
    }

    /// The live slide, if it is a song's: the follower follows it (a new song starts a new follower).
    private func sync() -> Bool {
        let live = Live.shared
        guard let cue = live.slide, let p = live.presentation(for: cue), p.kind == .song else {
            follower = nil; followingID = nil; state = "Waiting for a song"; return false
        }
        if followingID != p.id || follower == nil {
            let slides = p.ordered().map { VocalFollower.normalise($0.slide.plainText) }
            follower = VocalFollower(slides: slides, index: cue.index, flipWords: settings.vocalFlipWords)
            follower?.pace = wordGap
            followingID = p.id; expected = nil
            if #available(macOS 26, *), let h = hearing as? GuideHearing {
                let vocab = Array(Set(p.ordered().flatMap { $0.slide.plainText.components(separatedBy: .newlines) }))
                Task { await h.setVocabulary(vocab) }
            }
        } else if let f = follower, cue.index != f.index, cue.index != expected {
            follower?.moved(to: cue.index)             // the operator moved it: follow from there
            settled = []; guess = []                   // words before the click don't place it
        }
        if let (pid, si, n) = foundProgress, followingID == pid, cue.index == si {
            follower?.found(at: si, progress: n); foundProgress = nil
        }
        if let f = follower {
            let words = f.slides.indices.contains(f.index) ? f.slides[f.index].count : 0
            state = "\(p.name) · slide \(f.index + 1)" + (words == 0 ? " · blank" : " · \(f.progress) of \(words) words") + (f.locked ? " · locked" : " · listening")
                + String(format: " · heard %.1f s late, %.2f s a word", latency, wordGap)
        }
        return true
    }

    private func heard(_ words: [GuideCalls.Word], final: Bool, now: Double) {
        // The recogniser's settled words, each with its time: a word counts once, only when it starts after the
        // last counted word ended ("Lord Lord we...").
        var fresh: [GuideCalls.Word] = []
        for w in words.sorted(by: { $0.start < $1.start }) where w.start >= consumedEnd - 0.08 {
            fresh.append(w); consumedEnd = max(consumedEnd, w.end)
        }
        guard !fresh.isEmpty else { return }
        // The singer's pace (start to start), and how late the settled words come (reported only).
        for w in fresh {
            lags.append(max(0, now - w.end)); if lags.count > 16 { lags.removeFirst() }
            if let p = lastStart, w.start - p > 0.08, w.start - p < 1.5 { gaps.append(w.start - p); if gaps.count > 16 { gaps.removeFirst() } }
            lastStart = w.start
        }
        if !gaps.isEmpty { wordGap = gaps.sorted()[gaps.count / 2] }
        updateLead()
        // The settled words replace the guess they settle. When guesses already placed them they
        // aren't placed again: they come seconds late, and the singer is on by then.
        let tokens = fresh.flatMap { VocalFollower.normalise($0.text) }
        settled = Array((settled + tokens).suffix(VocalFollower.tailWords))
        let guessed = guessedSinceFinal
        guessedSinceFinal = false; guess = []
        if guessed { return }
        placeTail(at: fresh.last?.end ?? now, shown: fresh.map(\.text))
    }

    /// A quick guess: the words since the last settled ones, as heard so far. Placed at once with the
    /// settled words before it; a revised guess just replaces the old one.
    func guessed(_ text: String, audioEnd: Double, now: Double) {
        let tokens = VocalFollower.normalise(text)
        guard !tokens.isEmpty, tokens != guess else { return }
        let new = tokens.count > guess.count && Array(tokens.prefix(guess.count)) == guess ? Array(tokens.dropFirst(guess.count)) : []
        guess = tokens; guessedSinceFinal = true
        placeTail(at: now, shown: new)
    }

    /// How late the settled words come (median, reported only), and the singer's pace for the follower.
    private func updateLead() {
        if !lags.isEmpty { latency = lags.sorted()[lags.count / 2] }
        leadWords = 0
        follower?.flipWords = settings.vocalFlipWords
        follower?.pace = wordGap
    }

    /// The last words heard (settled, then the current guess) placed in the live song, or, with no song up,
    /// used to find it.
    private func placeTail(at t: Double, shown: [String]) {
        heardWords += shown
        if heardWords.count > 16 { heardWords.removeFirst(heardWords.count - 16) }
        let words = Array((settled + guess).suffix(VocalFollower.tailWords))
        tail = words
        guard sync() else { findSong(); return }
        if case .go(let j) = follower?.place(words, at: t) { put(j, why: "heard \u{201C}\(words.suffix(3).joined(separator: " "))\u{201D}") }
    }

    /// No song is up: the last four words heard, in one slide of one song in the service on screen, put
    /// that slide up (locked, part way through). Two songs with those words, or fewer than four words, do nothing.
    private func findSong() {
        let store = Store.shared, live = Live.shared
        guard tail.count >= 4, let plID = UIState.shared.playlistID ?? store.currentPlaylist?.id, let pl = store.playlist(plID) else { return }
        let t = Array(tail.suffix(4))
        var hits: [(item: Int, slide: Int, words: Int)] = []
        for (i, it) in pl.items.enumerated() {
            guard case .presentation(let id) = it.kind, let p = store.presentation(id), p.kind == .song else { continue }
            if hits.contains(where: { pl.items[$0.item].kind == it.kind }) { continue }   // the same song twice: its first place
            for (si, ps) in p.ordered().enumerated() {
                let w = VocalFollower.normalise(ps.slide.plainText)
                guard w.count >= 4 else { continue }
                if let k = (0...(w.count - 4)).first(where: { k in zip(t, w[k..<k + 4]).allSatisfy { VocalFollower.same($0, $1) } }) {
                    hits.append((i, si, k + 4)); break
                }
            }
        }
        guard hits.count == 1, let h = hits.first, case .presentation(let pid) = pl.items[h.item].kind else { return }
        foundProgress = (pid, h.slide, h.words)
        live.perform(.triggerPlaylistItem(playlist: plID, item: h.item, slide: h.slide), source: "singer")
        tail = []
        let name = store.presentation(pid)?.name ?? "the song"
        lastMove = "Found \(name), slide \(h.slide + 1)"
        Live.shared.log("Singer: found \(name), slide \(h.slide + 1) (heard \u{201C}\(t.joined(separator: " "))\u{201D})")
    }

    private func check() {
        let pk = VocalFollow.level; VocalFollow.level = 0
        if pk > 0.015 { lastLoud = Date() }                       // about -36 dB
        guard sync(), #available(macOS 26, *), let h = hearing as? GuideHearing else { return }
        let quiet = Date().timeIntervalSince(lastLoud) > 0.6
        if case .go(let j) = follower?.tick(now: h.heardSeconds, quiet: quiet) { put(j, why: "singing stopped") }
    }

    private func put(_ j: Int, why: String) {
        let live = Live.shared
        guard let cue = live.slide else { return }
        expected = j
        if let pl = cue.playlistID, let item = cue.itemIndex {
            live.perform(.triggerPlaylistItem(playlist: pl, item: item, slide: j), source: "singer")
        } else {
            live.perform(.triggerSlide(presentation: cue.presentationID, index: j), source: "singer")
        }
        lastMove = "Slide \(j + 1): \(why)"
        Live.shared.log("Singer: slide \(j + 1) (\(why))")
    }
}
