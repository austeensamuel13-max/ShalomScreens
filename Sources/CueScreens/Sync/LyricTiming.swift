import Foundation
import Speech
import AVFoundation

/// Slide timing from the song's own audio. Played tracks have no lead vocal, but they have backing
/// vocals, and the original recording has the whole lyric. CueScreens listens once, on this Mac (Apple's
/// on-device speech recognition, nothing leaves the Mac), finds where each line is sung, and saves the times as
/// the song's timing. Slides then land where the words do, with the song's own ebb and flow, wherever the
/// playback app jumps. Saved like a timing recorded by hand: a playback app's song map never replaces it, and
/// Record timing or Clear timing changes it.
///
/// Sources, in the playback track's own time: vocal stems (BGVs, vocals, choir) and full mixes found beside them.
/// The original recording, chosen on its own, is lined up to them first: the offset most same-word pairs agree on.
/// Click, cue, guide and instrument stems are never heard.
enum LyricTiming {
    struct Word { var start: Double; var end: Double; var text: String }
    struct Source { var url: URL; var inTrackTime: Bool }

    struct Result {
        var cues: [SlideCue]
        var heard: Int          // slides placed from words heard
        var worded: Int         // slides with words
        var total: Int
        var offset: Double?     // the recording's offset to the track, when one was lined up
        var loudness: [String: [Float]]? = nil   // the band each second, by part, from the same audio (SongLoudness)
    }

    // MARK: Choosing what to hear

    private static let skip = ["click", "cue", "guide", "count", "metronome", "tempo"]
    private static let vocal = ["vox", "vocal", "bgv", "choir", "alto", "tenor", "soprano", "harmon", "lead", "sing"]
    private static let instrument = ["drum", "bass", "gtr", "guitar", "eg", "ag", "acoustic", "electric", "key", "piano",
                                     "organ", "synth", "pad", "string", "perc", "loop", "fx", "sub", "tamb", "shaker",
                                     "kick", "snare", "bell", "mellotron", "aux", "horn", "brass", "sweep", "crash"]
    private static let audioTypes = ["wav", "aif", "aiff", "mp3", "m4a", "caf", "flac"]

    enum Kind { case skip, vocal, instrument, mix }

    static func kind(_ url: URL) -> Kind {
        let words = url.deletingPathExtension().lastPathComponent.lowercased()
            .split(whereSeparator: { !$0.isLetter }).map(String.init)
        func has(_ list: [String]) -> Bool { words.contains { w in list.contains { w == $0 || (w.count > 3 && w.hasPrefix($0)) } } }
        if has(skip) { return .skip }
        if has(vocal) { return .vocal }
        if has(instrument) { return .instrument }
        return .mix
    }

    /// Folders give their vocal stems (and their full mixes, which run in the same time); files chosen on their
    /// own are original recordings to line up, unless nothing else was chosen.
    static func sources(_ picked: [URL]) -> [Source] {
        var track: [Source] = [], recordings: [URL] = []
        for u in picked {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let files = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil)) ?? []
                let audio = files.filter { audioTypes.contains($0.pathExtension.lowercased()) }
                let vocals = audio.filter { kind($0) == .vocal }
                let mixes = audio.filter { kind($0) == .mix }
                track += (vocals + mixes).map { Source(url: $0, inTrackTime: true) }
            } else if audioTypes.contains(u.pathExtension.lowercased()), kind(u) != .skip {
                if kind(u) == .vocal { track.append(Source(url: u, inTrackTime: true)) } else { recordings.append(u) }
            }
        }
        // A recording alone is all there is to go by: take it as the track's time.
        return track + recordings.map { Source(url: $0, inTrackTime: track.isEmpty) }
    }

    // MARK: Hearing

    @available(macOS 26, *)
    static func hear(_ url: URL) async throws -> [Word] {
        let t = SpeechTranscriber(locale: Locale(identifier: "en-US"), transcriptionOptions: [], reportingOptions: [],
                                  attributeOptions: [.audioTimeRange])
        if let req = try await AssetInventory.assetInstallationRequest(supporting: [t]) { try await req.downloadAndInstall() }
        let analyzer = SpeechAnalyzer(modules: [t])
        let file = try AVAudioFile(forReading: url)
        let collect = Task { () -> [Word] in
            var out: [Word] = []
            for try await r in t.results {
                for run in r.text.runs {
                    guard let tr = run.audioTimeRange else { continue }
                    let w = String(r.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                    if !w.isEmpty { out.append(Word(start: tr.start.seconds, end: tr.end.seconds, text: w)) }
                }
            }
            return out
        }
        try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
        return try await collect.value
    }

    static func norm(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.lowercaseLetters.contains($0) || $0 == "'" }.map(Character.init))
    }

    /// How far a recording runs behind the track: the shift most same-word pairs agree on (quarter second bins,
    /// then the mean of the pairs near the winner). Nil when too few agree.
    static func offset(_ rec: [Word], to ref: [Word]) -> Double? {
        var diffs: [Double] = []
        for a in rec where norm(a.text).count > 2 {
            let na = norm(a.text)
            for b in ref where abs(b.start - a.start) < 20 && norm(b.text) == na { diffs.append(b.start - a.start) }
        }
        guard !diffs.isEmpty else { return nil }
        var bins: [Int: Int] = [:]
        for d in diffs { bins[Int((d * 4).rounded()), default: 0] += 1 }
        guard let best = bins.keys.max(by: { k1, k2 in
            (bins[k1 - 1, default: 0] + bins[k1]! + bins[k1 + 1, default: 0]) < (bins[k2 - 1, default: 0] + bins[k2]! + bins[k2 + 1, default: 0])
        }) else { return nil }
        let near = diffs.filter { abs($0 - Double(best) / 4) < 0.4 }
        return near.count >= 8 ? near.reduce(0, +) / Double(near.count) : nil
    }

    // MARK: Lining words up with slides

    private static func similar(_ a: [Character], _ b: [Character]) -> Double {
        if a == b { return 1 }
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var prev = Array(0...b.count), cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
            swap(&prev, &cur)
        }
        return 1 - Double(prev[b.count]) / Double(max(a.count, b.count))
    }

    /// Each lyric word to the heard word sung there (or none), in order: a global alignment that tolerates
    /// missed and misheard words.
    static func alignWords(_ lyric: [String], _ heard: [String]) -> [Int?] {
        let n = lyric.count, m = heard.count
        guard n > 0, m > 0 else { return Array(repeating: nil, count: n) }
        let L = lyric.map(Array.init), H = heard.map(Array.init)
        var score = [[Double]](repeating: [Double](repeating: 0, count: m + 1), count: n + 1)
        var back = [[UInt8]](repeating: [UInt8](repeating: 0, count: m + 1), count: n + 1)
        var sim = [[Double]](repeating: [Double](repeating: 0, count: m), count: n)
        for i in 0..<n { for j in 0..<m { sim[i][j] = similar(L[i], H[j]) } }
        for i in 1...n { score[i][0] = score[i - 1][0] - 0.5; back[i][0] = 1 }
        for j in 1...m { score[0][j] = score[0][j - 1] - 0.3; back[0][j] = 2 }
        for i in 1...n {
            for j in 1...m {
                let r = sim[i - 1][j - 1]
                let a = score[i - 1][j - 1] + (r > 0.6 ? 2 * r - 1 : -1)
                let b = score[i - 1][j] - 0.5, c = score[i][j - 1] - 0.3
                if a >= b && a >= c { score[i][j] = a; back[i][j] = 0 }
                else if b >= c { score[i][j] = b; back[i][j] = 1 }
                else { score[i][j] = c; back[i][j] = 2 }
            }
        }
        var out = [Int?](repeating: nil, count: n)
        var i = n, j = m
        while i > 0 || j > 0 {
            if i > 0 && j > 0 && back[i][j] == 0 {
                if sim[i - 1][j - 1] > 0.6 { out[i - 1] = j - 1 }
                i -= 1; j -= 1
            } else if i > 0 && (back[i][j] == 1 || j == 0) { i -= 1 } else { j -= 1 }
        }
        return out
    }

    /// The song's timing from the words heard. `lead` brings each sung slide up that much early, so the words are
    /// there before the singer.
    static func timing(_ p: Presentation, words: [Word], lead: Double) -> Result {
        let order = p.ordered()
        let heard = words.map { norm($0.text) }
        var lyric: [String] = [], owner: [Int] = [], place: [Int] = []
        let slideWords = order.map { ps in ps.slide.plainText.split(whereSeparator: { $0.isWhitespace }).map { norm(String($0)) }.filter { !$0.isEmpty } }
        for (si, ws) in slideWords.enumerated() { for (k, w) in ws.enumerated() { lyric.append(w); owner.append(si); place.append(k) } }
        let match = alignWords(lyric, heard)

        // Each slide's start from its first word heard, less the words before it at a sung pace.
        var start = [Double?](repeating: nil, count: order.count)
        var lastEnd = [Double?](repeating: nil, count: order.count)
        for (k, hit) in match.enumerated() {
            guard let j = hit else { continue }
            let s = owner[k]
            if start[s] == nil { start[s] = max(0, words[j].start - Double(place[k]) * 0.3) }
            lastEnd[s] = max(lastEnd[s] ?? 0, words[j].end)
        }
        // Keep the longest run of starts that move forward (at least 0.8 s apart); the rest were misheard.
        let timed = start.indices.filter { start[$0] != nil }
        var best = [Int](repeating: 1, count: timed.count), prevIx = [Int](repeating: -1, count: timed.count)
        for a in timed.indices {
            for b in 0..<a where start[timed[b]]! + 0.8 <= start[timed[a]]! && best[b] + 1 > best[a] { best[a] = best[b] + 1; prevIx[a] = b }
        }
        var keep = Set<Int>()
        if var k = best.indices.max(by: { best[$0] < best[$1] }) {
            while k >= 0 { keep.insert(timed[k]); k = prevIx[k] }
        }
        for i in start.indices where !keep.contains(i) { start[i] = nil; lastEnd[i] = nil }
        let heardCount = keep.count

        // The rest between their neighbours: sung slides by their words, wordless ones (instrumentals, the end)
        // a moment after the last line before them.
        var t = start
        var i = 0
        while i < t.count {
            guard t[i] == nil else { i += 1; continue }
            var j = i; while j < t.count && t[j] == nil { j += 1 }
            let weights = (i..<j).map { Double(max(1, slideWords[$0].count)) }
            let before = i > 0 ? t[i - 1] : nil, after = j < t.count ? t[j] : nil
            if let b = before {
                let end = lastEnd[i - 1] ?? b + 0.3 * Double(slideWords[i - 1].count)
                var from = max(b + 0.8, end + (slideWords[i].isEmpty ? 1.0 : 0.2))
                if let a = after { from = min(from, a - 0.5) }
                // After the last line heard there is no next slide to share the time with: sung slides go at a
                // sung pace, wordless ones (an outro, then the ending) four seconds each, so an outro is seen.
                var tail = 0.0
                for k in i..<j { tail += slideWords[k].isEmpty ? 4.0 : 0.3 * Double(slideWords[k].count) }
                let span: Double = after.map { $0 - from } ?? tail
                var w = weights
                if after == nil { for k in i..<j where slideWords[k].isEmpty { w[k - i] = 4.0 / 0.3 } }
                var cum = 0.0
                for (n, k) in (i..<j).enumerated() { t[k] = from + span * cum / w.reduce(0, +); cum += w[n] }
            } else if let a = after {
                // Before the first line heard: sung slides at a sung pace back from it, and wordless ones (an
                // intro, a title) from the top of the song, so they are up for the intro instead of flashing past
                // a moment before the first line (Tremble's intro had 0.3 s).
                var rest = weights.reduce(0, +)
                for (n, k) in (i..<j).enumerated() {
                    if !slideWords[k].isEmpty { t[k] = max(0, a - 0.3 * rest) }
                    rest -= weights[n]
                }
                // Wordless runs share the time from the one before them (or the top) to the next slide evenly:
                // an intro sung twice in the arrangement gets half the intro each, not 0 s and 0.3 s.
                var k = i
                while k < j {
                    guard t[k] == nil else { k += 1; continue }
                    var e = k; while e < j && t[e] == nil { e += 1 }
                    let from = k > i ? t[k - 1]! : 0, to = e < j ? t[e]! : a
                    let step = max(0, to - from) / Double(e - k + (k > i ? 1 : 0))
                    for (n, x) in (k..<e).enumerated() { t[x] = from + step * Double(n + (k > i ? 1 : 0)) }
                    k = e
                }
            }
            i = j
        }
        var cues: [SlideCue] = []
        var last = -1.0
        for (k, ps) in order.enumerated() {
            guard var time = t[k] else { continue }
            if !slideWords[k].isEmpty { time = max(0, time - lead) }
            time = max(time, last + 0.3)
            last = time
            if let (id, occ) = p.occurrence(at: ps.index) { cues.append(SlideCue(slideID: id, occurrence: occ, time: (time * 100).rounded() / 100)) }
        }
        return Result(cues: cues, heard: heardCount, worded: slideWords.filter { !$0.isEmpty }.count, total: order.count, offset: nil)
    }

    // MARK: The whole job

    /// Hears the sources, lines a recording up with the track, times the presentation's slides and saves them.
    /// Listening jobs still going (the tool check waits for them).
    @MainActor static var running = 0

    /// Every word sung in the chosen audio, in the track's time: vocal stems and mixes as they are, recordings
    /// lined up to them by the offset most same-word pairs agree on, repeats a moment apart merged.
    @MainActor
    static func listen(_ picked: [URL], progress: @escaping @MainActor (String) -> Void) async throws -> (words: [Word], offset: Double?) {
        let srcs = sources(picked)
        guard #available(macOS 26, *) else { throw TimingError("Timing from audio needs macOS 26 (Tahoe) or later on this Mac.") }
        guard !srcs.isEmpty else { throw TimingError("No vocal stems, mixes or recordings there. Choose the song's stem folder or its recording.") }
        var track: [Word] = [], recs: [[Word]] = []
        for (n, s) in srcs.enumerated() {
            progress("Listening to \(s.url.deletingPathExtension().lastPathComponent) (\(n + 1) of \(srcs.count))")
            let w = try await hear(s.url)
            if s.inTrackTime { track += w } else { recs.append(w) }
        }
        var off: Double? = nil
        for r in recs {
            if track.isEmpty { track += r; continue }
            guard let o = offset(r, to: track) else { progress("The recording didn't line up with the stems, so it was left out"); continue }
            off = o
            track += r.map { Word(start: $0.start + o, end: $0.end + o, text: $0.text) }
        }
        track.sort { $0.start < $1.start }
        var merged: [Word] = []
        for w in track {
            if let l = merged.last, norm(l.text) == norm(w.text), w.start - l.start < 0.6 { continue }
            merged.append(w)
        }
        return (merged, off)
    }

    @MainActor
    static func run(presentation id: UUID, picked: [URL], bpm: Double?, save: Bool = true, progress: @escaping @MainActor (String) -> Void) async throws -> Result {
        guard Store.shared.presentation(id) != nil else { throw TimingError("That song isn't in the library.") }
        running += 1
        defer { running -= 1 }
        let (merged, off) = try await listen(picked, progress: progress)
        guard !merged.isEmpty else { throw TimingError("No words were heard in that audio.") }
        progress("Matching \(merged.count) words to the slides")
        guard var p = Store.shared.presentation(id) else { throw TimingError("That song isn't in the library.") }
        let lead = bpm.map { 30 / max(40, $0) } ?? 0.35          // half a beat early
        var r = timing(p, words: merged, lead: lead)
        r.offset = off
        // How loud the band plays, from the same audio, for CueLights' lighting.
        progress("Measuring how the band builds")
        r.loudness = await Task.detached { SongLoudness.measure(picked, offset: off) }.value
        guard save else { return r }            // the caller decides where it goes (DirectorFeed.autoTime)
        p = Store.shared.presentation(id) ?? p   // as it is now: it may have been edited while the audio was measured
        p.timeline = r.cues
        p.timelineFromMap = false
        if let l = r.loudness { p.loudness = l }
        Store.shared.update(p)
        Live.shared.log("Timing: \(p.name), \(r.heard) of \(r.worded) sung slides placed by ear, \(r.cues.count) timed")
        return r
    }

    struct TimingError: LocalizedError {
        var message: String
        init(_ m: String) { message = m }
        var errorDescription: String? { message }
    }
}
