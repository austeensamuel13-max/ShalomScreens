import Foundation

/// Following the band from any track app by its guide track. MultiTracks Playback, Prime,
/// Ableton sets and Loop Community all play a guide (cue) track that speaks the section before the band gets
/// there: "Chorus, two, three, four" in MultiTracks' style, or just "Chorus" in others. CueScreens hears that track
/// (the church routes the guide output into the Mac), and each call becomes a Churchfront Sync section message
/// for the song that is current. Nothing about the track app has to change, and nothing leaves the Mac.
///
/// This file is the part with no audio and no app in it, so a headless test can run it: words in, calls out,
/// when each call's section starts, and which of the song's groups it means.
enum GuideCalls {
    struct Word: Hashable { var start: Double; var end: Double; var text: String }

    /// A section call heard on the guide.
    struct Call: Hashable {
        var name: String?        // "Verse 2", "Chorus", "Pre-Chorus"; nil for a count with no name ("two, three, four")
        var time: Double         // start of the call, in the guide's time
        var counts: [Double]     // starts of the count words after it ("two", "three", "four")
        var lastCount: Int?      // the last number counted
    }

    // MARK: Words

    /// What the guide calls each section, as heard, to the name CueScreens shows. Two-word names come first.
    static let sections: [(words: [String], name: String)] = [
        (["pre", "chorus"], "Pre-Chorus"), (["prechorus"], "Pre-Chorus"), (["pre"], "Pre-Chorus"),
        (["post", "chorus"], "Post-Chorus"), (["postchorus"], "Post-Chorus"),
        (["turn", "around"], "Turnaround"), (["turnaround"], "Turnaround"), (["turn"], "Turnaround"),
        (["intro"], "Intro"), (["verse"], "Verse"), (["chorus"], "Chorus"), (["refrain"], "Refrain"),
        (["bridge"], "Bridge"), (["tag"], "Tag"), (["interlude"], "Interlude"), (["instrumental"], "Instrumental"),
        (["outro"], "Outro"), (["ending"], "Ending"), (["vamp"], "Vamp"), (["breakdown"], "Breakdown"),
        (["channel"], "Channel"), (["hook"], "Hook"), (["solo"], "Solo"), (["coda"], "Coda"),
        (["exhortation"], "Exhortation"), (["spontaneous"], "Spontaneous"),
    ]

    static let numberWords: [String: Int] = [
        "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10,
        "to": 2, "too": 2, "for": 4, "won": 1, "tree": 3,
    ]

    /// A heard word as plain lowercase tokens: "Pre-Chorus," is "pre chorus", "2." is "2".
    static func tokens(_ s: String) -> [String] {
        s.lowercased().replacingOccurrences(of: "-", with: " ")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    /// The number a token says, or nil. Homophones ("to", "for") only count inside a count, see `calls`.
    static func number(_ t: String, strict: Bool = false) -> Int? {
        if let n = Int(t) { return n }
        if strict, ["to", "too", "for", "won", "tree"].contains(t) { return nil }
        return numberWords[t]
    }

    // MARK: Calls

    /// Every call in a run of heard words, in order.
    ///
    /// A number after a section word is the section's number ("Verse two") unless the next number follows it
    /// ("Verse, two, three, four" is MultiTracks counting the bar in, and the section is just Verse). Counts that
    /// follow are kept: they give the bar's tempo, and the section starts on the beat after the last one.
    /// A count with no section word before it ("two, three, four") is a call with no name: something changes,
    /// the guide didn't say what. A count-in before the first call of a song is left out.
    static func calls(_ words: [Word]) -> [Call] {
        // Flatten to tokens with times.
        var toks: [(t: String, start: Double)] = []
        for w in words { for t in tokens(w.text) { toks.append((t, w.start)) } }
        var out: [Call] = []
        var i = 0
        func countRun(from j: Int, expecting first: Int?) -> (times: [Double], last: Int?, next: Int) {
            var times: [Double] = [], last: Int? = nil, k = j
            var want = first
            while k < toks.count, let n = number(toks[k].t) {
                if let w = want, n != w { break }
                if let prev = times.last, toks[k].start - prev > 2.5 { break }
                times.append(toks[k].start); last = n; want = n + 1; k += 1
            }
            return (times, last, k)
        }
        while i < toks.count {
            // A section word (two-word names first).
            var matched: (len: Int, name: String)?
            for s in sections {
                let n = s.words.count
                guard i + n <= toks.count else { continue }
                if Array(toks[i..<i + n].map(\.t)) == s.words { matched = (n, s.name); break }
            }
            if let m = matched {
                // "Pre" alone is only Pre-Chorus when nothing else explains it.
                let start = toks[i].start
                var j = i + m.len
                var name = m.name
                var counts: [Double] = [], last: Int? = nil
                if j < toks.count, let n = number(toks[j].t, strict: true) {
                    let followed = j + 1 < toks.count && number(toks[j + 1].t) == n + 1 && toks[j + 1].start - toks[j].start < 2.5
                    if followed, n >= 2 {
                        // "Verse, two, three, four": the two is the count.
                        let r = countRun(from: j, expecting: n); counts = r.times; last = r.last; j = r.next
                    } else {
                        // "Verse two." then maybe its own count ("Verse two, one, two"? rare): the number is the section's.
                        name += " \(n)"; j += 1
                        let r = countRun(from: j, expecting: nil)
                        if r.times.count >= 2 { counts = r.times; last = r.last; j = r.next }
                    }
                } else if j < toks.count, number(toks[j].t) != nil {
                    // A homophone after a section word: "Chorus to three four" is a count, "Verse to" is not a number.
                    let r = countRun(from: j, expecting: nil)
                    if r.times.count >= 2 { counts = r.times; last = r.last; j = r.next }
                }
                out.append(Call(name: name, time: start, counts: counts, lastCount: last))
                i = j
                continue
            }
            // A bare count: two or more numbers in a row, after the song's first call.
            if number(toks[i].t, strict: true) != nil {
                let r = countRun(from: i, expecting: nil)
                if r.times.count >= 2, let first = number(toks[i].t), first <= 2 || out.last.map({ toks[i].start - $0.time > 6 }) == true {
                    // The tail of a call's count ("Interlude 2." then "Three, four.") joins that call instead.
                    if var prev = out.last, let pl = prev.lastCount ?? (prev.name.flatMap { Int($0.split(separator: " ").last ?? "") }),
                       first == pl + 1, toks[i].start - (prev.counts.last ?? prev.time) < 2.5 {
                        if prev.lastCount == nil, let nm = prev.name, let sp = nm.lastIndex(of: " ") {
                            // "Interlude 2, three, four": the 2 was the count's, so the section is Interlude.
                            prev.name = String(nm[..<sp])
                        }
                        prev.counts += r.times; prev.lastCount = r.last
                        out[out.count - 1] = prev
                    } else if !out.isEmpty {
                        out.append(Call(name: nil, time: toks[i].start, counts: Array(r.times.dropFirst()), lastCount: r.last))
                    }
                    i = r.next
                    continue
                }
            }
            i += 1
        }
        // The same call heard twice in a row (a repeated word, or a result heard again) is one call.
        var merged: [Call] = []
        for c in out {
            if let p = merged.last, p.name == c.name, c.time - p.time < 3 { continue }
            // "Bridge 1, breakdown": a breakdown said straight after a section is how to play it, not a section.
            if c.name == "Breakdown", let p = merged.last, p.name != nil, c.time - p.time < 2.5 { continue }
            merged.append(c)
        }
        return merged
    }

    // MARK: When the section starts

    /// When a call's section starts: the guide speaks a bar or so BEFORE the section, so a call is
    /// "next section is X", not "X now". Explicit, in the Sync panel:
    /// - `count` (the default): on the beat after the guide's count ("Chorus, two, three, four" | here). The count
    ///   gives its own tempo. A call with no count falls back to `bars` when the tempo is known, else `seconds`.
    /// - `bars`: this many bars after the call starts, at the tempo from MIDI clock or the song.
    /// - `seconds`: this many seconds after the call starts.
    /// - `call`: the moment the call is heard (for guides that speak on the downbeat).
    enum Timing: String, CaseIterable { case count, bars, seconds, call }

    struct TimingSettings {
        var timing: Timing = .count
        var bars: Double = 1
        var seconds: Double = 2
        var bpm: Double?               // MIDI clock, else the song's
        var beatsPerBar = 4
    }

    static func fireTime(_ c: Call, _ s: TimingSettings) -> Double {
        func byBars() -> Double? {
            guard let bpm = s.bpm, bpm > 20 else { return nil }
            return c.time + s.bars * Double(max(1, s.beatsPerBar)) * 60 / bpm
        }
        switch s.timing {
        case .call: return c.time
        case .seconds: return c.time + s.seconds
        case .bars: return byBars() ?? (c.time + s.seconds)
        case .count:
            if c.counts.count >= 2, let last = c.counts.last {
                let gaps = zip(c.counts.dropFirst(), c.counts).map { $0 - $1 }.sorted()
                let beat = gaps[gaps.count / 2]
                // Counted to four (or the bar's length): the section is on the next beat. Cut short (only "two,
                // three" heard so far, or the recogniser lost the four): the beats still to come.
                let target = max(s.beatsPerBar, c.lastCount ?? 4, 4)
                let remaining = max(1, target - (c.lastCount ?? target) + 1)
                return last + beat * Double(remaining)
            }
            return byBars() ?? (c.time + s.seconds)
        }
    }

    // MARK: Which group

    /// A group or call name as words to compare: lowercase, no punctuation, numbers as digits ("Verse One" is
    /// "verse 1", "Pre-Chorus" is "prechorus", "Turn Around" is "turnaround", "Chorus x2" is "chorus").
    static func key(_ s: String) -> (base: String, number: Int?) {
        var t = tokens(s).filter { !($0.hasPrefix("x") && Int($0.dropFirst()) != nil) }
        var n: Int?
        if let last = t.last, t.count > 1, let v = Int(last) ?? numberWords[last].flatMap({ ["to", "too", "for", "won", "tree"].contains(last) ? nil : $0 }) {
            n = v; t.removeLast()
        }
        var base = t.joined()
        if base == "turn" { base = "turnaround" }
        if base == "pre" { base = "prechorus" }
        if base == "end" { base = "ending" }
        return (base, n)
    }

    /// Sections a church may have named differently: tried only when the called name has no group at all.
    static let alternatives: [String: [String]] = [
        "refrain": ["chorus", "tag"], "chorus": ["refrain"], "prechorus": ["channel", "lift", "climb"],
        "turnaround": ["interlude", "instrumental"], "instrumental": ["interlude", "turnaround"],
        "interlude": ["instrumental", "turnaround"], "outro": ["ending", "tag"], "ending": ["outro", "end"],
        "tag": ["ending", "outro"], "postchorus": ["tag", "refrain"], "solo": ["instrumental", "interlude"],
        "vamp": ["tag"],
    ]

    /// The group a call means, among the song's group names in play order (each group's first slide).
    /// Same name and number first; then the same name with no number ("Verse 2" when the slides only say Verse;
    /// "Chorus" when they say Chorus 1, Chorus 2: the next one after `after`, the play position on screen);
    /// then the alternatives. Nil when the song has nothing like it.
    static func group(for call: String, in groups: [String], after: Int = -1) -> (name: String, index: Int)? {
        let want = key(call)
        let keyed = groups.enumerated().map { ($0.offset, $0.element, key($0.element)) }
        func pick(_ hits: [(Int, String, (base: String, number: Int?))]) -> (name: String, index: Int)? {
            guard !hits.isEmpty else { return nil }
            let h = hits.first(where: { $0.0 > after }) ?? hits[0]
            return (h.1, h.0)
        }
        for base in [want.base] + (alternatives[want.base] ?? []) {
            let same = keyed.filter { $0.2.base == base }
            guard !same.isEmpty else { continue }
            if let n = want.number {
                if let hit = pick(same.filter { $0.2.number == n }) { return hit }
                // "Verse 2" with only "Verse" groups, or with "Verse 1" and no 2: the next of that name.
            }
            return pick(same)
        }
        return nil
    }

    // MARK: Live

    /// Follows the recogniser as it hears the guide live and says when each call's section starts.
    ///
    /// Measured with a cue track played in real time: the recogniser's settled words, with exact
    /// times, come only after the count is over ("four" spoken at 50.0 s, settled at 52.1 s), after the section
    /// has started (50.8 s). Its quick guesses come within about 1.5 s of each word but carry no word times. So a
    /// call is taken from the guesses (its time put 1.5 s before it was guessed), and in a counting guide the
    /// section fires when the guessed count reaches the bar's last beat ("Chorus, two, three, four" | here).
    /// Settled words correct the name and, when they come in time, the moment. A call fires once.
    final class Tracker {
        struct Pending {
            var call: Call
            var fireAt: Double
            var exact = false          // timed from settled words
            var fired = false
            var heardAt: Double
        }
        var settings: TimingSettings
        /// How long after a word starts the recogniser first guesses it.
        var guessLag = 1.5
        private(set) var pending: [Pending] = []
        /// Whether this guide counts its bars in (learned from the settled words; MultiTracks does, others don't).
        private(set) var counting: Bool?
        private var finals: [Word] = []

        init(settings: TimingSettings) { self.settings = settings }

        private func same(_ a: Call, _ b: Call, within: Double) -> Bool {
            guard abs(a.time - b.time) < within else { return false }
            switch (a.name, b.name) {
            case (nil, nil): return true
            case let (x?, y?): return GuideCalls.key(x).base == GuideCalls.key(y).base
            default: return false
            }
        }

        private var countTarget: Int { max(4, settings.beatsPerBar) }

        /// Before the count is heard: a counting guide waits for its count (a safety a bar and a half on);
        /// otherwise the setting's bars or seconds.
        private func provisional(_ c: Call) -> Double {
            if settings.timing == .count, counting == true { return c.time + 6 }
            return GuideCalls.fireTime(Call(name: c.name, time: c.time, counts: [], lastCount: nil), settings)
        }

        func heard(_ words: [Word], final: Bool, now: Double) {
            if final {
                finals.append(contentsOf: words)
                if let last = finals.last?.start { finals.removeAll { last - $0.start > 30 } }
                for c in GuideCalls.calls(finals) {
                    if c.counts.count >= 2 { counting = true } else if c.name != nil, counting == nil { counting = false }
                    if let k = pending.lastIndex(where: { same($0.call, c, within: 5) }) {
                        guard !pending[k].fired else { continue }
                        pending[k].call = c
                        pending[k].exact = true
                        // A counting guide's call settled before its count: keep waiting for the count.
                        if !(settings.timing == .count && c.counts.count < 2 && counting == true) {
                            pending[k].fireAt = GuideCalls.fireTime(c, settings)
                        }
                    } else if now - c.time < 15 {
                        pending.append(Pending(call: c, fireAt: GuideCalls.fireTime(c, settings), exact: true, heardAt: now))
                    }
                }
            } else {
                // A guess: its words have no times of their own.
                let t = now - guessLag
                let guessed = words.map { Word(start: t, end: t, text: $0.text) }
                let found = GuideCalls.calls(guessed)
                // The count guessed on its own ("three, four" after "Turn around two"): it carries on the call
                // just heard.
                if found.isEmpty, settings.timing == .count,
                   let n = guessed.flatMap({ GuideCalls.tokens($0.text) }).compactMap({ GuideCalls.number($0) }).max(),
                   let k = pending.lastIndex(where: { !$0.fired && now - $0.heardAt < 6 }) {
                    pending[k].call.lastCount = n
                    if n >= countTarget { pending[k].fireAt = min(pending[k].fireAt, now) }
                }
                for c in found {
                    if let k = pending.lastIndex(where: { same($0.call, c, within: 5) || (!$0.exact && abs($0.call.time - c.time) < 5 && $0.call.name != nil && c.name != nil && $0.heardAt > now - 5) }) {
                        guard !pending[k].fired, !pending[k].exact else { continue }
                        // The newest guess names it best ("Chorus 2" becomes "Chorus" once "three" follows).
                        pending[k].call.name = c.name
                        pending[k].call.lastCount = c.lastCount
                        if settings.timing == .count, let n = c.lastCount, n >= countTarget { pending[k].fireAt = min(pending[k].fireAt, now) }
                    } else {
                        var p = Pending(call: c, fireAt: provisional(c), heardAt: now)
                        if settings.timing == .count, let n = c.lastCount, n >= countTarget { p.fireAt = now }
                        pending.append(p)
                    }
                }
            }
            pending.removeAll { now - $0.fireAt > 60 }
        }

        /// Calls whose section has started by `now`, each once.
        func due(now: Double) -> [Call] {
            var out: [Call] = []
            for k in pending.indices where !pending[k].fired && pending[k].fireAt <= now {
                pending[k].fired = true
                out.append(pending[k].call)
            }
            return out
        }
    }
}
