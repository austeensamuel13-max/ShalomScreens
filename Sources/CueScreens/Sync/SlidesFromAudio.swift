import Foundation

/// A song's slides made from its audio: the words heard in its vocal stems or recording, broken into
/// lines where the singer breathes, the lines into the song's sections (Director's, from the guide track's calls,
/// when Director has the song), two lines a slide, already timed. Claude's clean-up pass is off by default: Anthropic's API
/// can refuse it ("Output blocked by content filtering policy"), since the reply is a song's
/// lyrics. The words are as heard, for the operator to check (SongSelect is the licensed source for exact lyrics). The song is marked "Check the words" until someone has read it through,
/// and the church's CCLI license still covers showing it, as for any song.
@MainActor
enum SlidesFromAudio {
    struct Section { var name: String; var start: Double; var end: Double }
    struct Outcome {
        var presentation: Presentation
        var words: Int          // words heard
        var lines: Int
        var cleanedUp: Bool
        var note: String
    }
    struct Failure: LocalizedError { let text: String; var errorDescription: String? { text } }

    static var running = 0
    static let reviewNote = "Made from the song's audio: check the words before Sunday."

    /// Make (and save) the song. `sections` are the song's sections in track time (empty: found from long gaps).
    static func make(title: String, picked: [URL], sections: [Section], ccli: String? = nil, key: String? = nil,
                     cleanUp: Bool = false, minimumWords: Int = 30,
                     progress: @escaping @MainActor (String) -> Void = { _ in }) async throws -> Outcome {
        let (words, _) = try await LyricTiming.listen(picked, progress: progress)
        guard words.count >= minimumWords else {
            throw Failure(text: "Only \(words.count) words were heard in \(title)'s audio, too few to make its slides. A recording of the song, or a lead vocal stem, works best.")
        }
        // Lines: a breath (a gap of 0.7 s), or a long run of words, ends a line.
        var lines: [[LyricTiming.Word]] = []
        for w in words {
            if let last = lines.last?.last, w.start - last.end < 0.7, lines[lines.count - 1].count < 8,
               !(w.start - last.end > 0.35 && lines[lines.count - 1].count >= 5) {
                lines[lines.count - 1].append(w)
            } else {
                lines.append([w])
            }
        }
        // Sections: Director's, or a new section wherever the singing stops for 4 s or more.
        var secs = sections.sorted { $0.start < $1.start }
        if secs.isEmpty {
            var start = 0.0, n = 1
            for (i, l) in lines.enumerated() where i > 0 && l[0].start - lines[i - 1].last!.end >= 4 {
                secs.append(Section(name: "Section \(n)", start: start, end: l[0].start - 0.5)); n += 1
                start = l[0].start - 0.5
            }
            secs.append(Section(name: "Section \(n)", start: start, end: .infinity))
        }
        var text: [[String]] = secs.map { _ in [] }
        for l in lines {
            let t = l[0].start
            let i = secs.lastIndex(where: { $0.start <= t + 0.5 }) ?? 0
            text[i].append(line(l))
        }
        var draft: [(name: String, lines: [String])] = zip(secs, text).map { ($0.name, $1) }
        var cleaned = false
        if cleanUp, let better = await claudeCleanUp(title: title, draft: draft) { draft = better; cleaned = true }

        // Same name, different words: Director's guide calls can name a verse "Chorus". Sections that share a name
        // are one group only when their words mostly match; otherwise each gets its own ("Chorus 2"), so a verse never
        // shows during a chorus (What a Beautiful Name's verses and choruses were merged).
        func bag(_ l: [String]) -> Set<String> { Set(l.joined(separator: " ").lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)) }
        var variants: [String: [(lines: [String], name: String)]] = [:]
        for i in draft.indices where !draft[i].lines.isEmpty {
            let base = draft[i].name, key = base.lowercased(), b = bag(draft[i].lines)
            let known = variants[key] ?? []
            if let match = known.first(where: { v in let o = bag(v.lines); return Double(o.intersection(b).count) / Double(max(1, o.union(b).count)) >= 0.5 }) {
                draft[i].name = match.name
            } else {
                let name = known.isEmpty ? base : "\(base) \(known.count + 1)"
                draft[i].name = name
                variants[key, default: []].append((draft[i].lines, name))
            }
        }

        // Two lines a slide (three when one would be left on its own).
        let built: [(name: String, start: Double, end: Double?, slides: [String])] = zip(secs, draft).map { s, d in
            var slides: [String] = []
            var i = 0
            while i < d.lines.count {
                let take = d.lines.count - i == 3 ? 3 : min(2, d.lines.count - i)
                slides.append(d.lines[i..<(i + take)].joined(separator: "\n"))
                i += take
            }
            return (d.name, s.start, s.end.isFinite ? s.end : nil, slides)
        }
        var p = PlaybackSync.build(title: title, artist: nil, key: key, sections: built)
        if let ccli { p.ccli.songNumber = ccli }
        p.reviewNote = reviewNote
        // Timed by the same words it was made from.
        let r = LyricTiming.timing(p, words: words, lead: 0.35)
        p.timeline = r.cues
        p.timelineFromMap = false
        Store.shared.update(p)
        let note = "Made \(p.name) from its audio: \(words.count) words heard, \(lines.count) lines, \(p.groups.count) groups" + (cleaned ? ", cleaned up by Claude" : "") + ". Check the words before Sunday."
        Live.shared.log(note)
        return Outcome(presentation: p, words: words.count, lines: lines.count, cleanedUp: cleaned, note: note)
    }

    private static func line(_ l: [LyricTiming.Word]) -> String {
        var s = l.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while let c = s.last, ".,;:!?".contains(c) { s.removeLast() }
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    /// Claude's pass over the heard words. Nil (and the heard words are kept) when there is no key or it fails.
    private static func claudeCleanUp(title: String, draft: [(name: String, lines: [String])]) async -> [(name: String, lines: [String])]? {
        let key = await Task.detached { Keychain.get(Keychain.anthropic) }.value
        guard let key, !key.isEmpty else { Live.shared.log("Slides from audio: no Claude API key, so the heard words are kept as heard."); return nil }
        let client = ClaudeClient(apiKey: key, model: AssistantPrefs.claudeModel, effort: "low")
        let input = draft.map { ["section": $0.name, "lines": $0.lines] as [String: Any] }
        guard let inputJSON = try? JSONSerialization.data(withJSONObject: input), let inputText = String(data: inputJSON, encoding: .utf8) else { return nil }
        let system = """
            You tidy a church's worship song transcript that speech recognition made from the song's audio, so the \
            church can project it (they hold a CCLI license). Work only from the transcript given. Fix words that were \
            clearly misheard, judging by the surrounding lines and by repeated sections that should read the same; fix \
            capitalisation (capitalise names and pronouns for God); remove words that are clearly noise or a backing \
            vocal echo. Never add a line that is not in the transcript, never reorder sections, keep each section's \
            name, and keep about the same number of lines. No end punctuation. Reply with only the JSON array, in the \
            same shape: [{"section": name, "lines": [line, ...]}, ...].
            """
        let messages: [[String: Any]] = [["role": "user", "content": "Song: \(title)\n\nTranscript:\n\(inputText)"]]
        let reply: ClaudeClient.Reply
        do { reply = try await client.send(system: [["type": "text", "text": system]], tools: [], messages: messages, onText: { _ in }) }
        catch { Live.shared.log("Slides from audio: Claude's clean-up didn't run (\(error.localizedDescription)); the heard words are kept."); return nil }
        let text = reply.content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        guard let a = text.firstIndex(of: "["), let b = text.lastIndex(of: "]"),
              let arr = try? JSONSerialization.jsonObject(with: Data(text[a...b].utf8)) as? [[String: Any]],
              arr.count == draft.count else {
            Live.shared.log("Slides from audio: Claude's clean-up came back in another shape (\(reply.stopReason), \(text.prefix(120))); the heard words are kept.")
            return nil
        }
        let out = arr.compactMap { e -> (String, [String])? in
            guard let n = e["section"] as? String, let l = e["lines"] as? [String] else { return nil }
            return (n, l)
        }
        // Same sections in the same order, or it isn't used.
        guard out.count == draft.count, zip(out, draft).allSatisfy({ $0.0 == $1.name }) else { return nil }
        return out.map { (name: $0.0, lines: $0.1) }
    }
}
