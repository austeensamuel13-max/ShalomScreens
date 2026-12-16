import Foundation

/// Chord charts in ChordPro form (what MultiTracks and SongSelect export):
/// chords in brackets right before the syllable they land on, "[G]Amazing".
/// A chart is lined up with a song's slides so each slide keeps a
/// chord-marked copy of its words (`Slide.chords`) for the stage display.
enum ChordChart {
    struct Chart {
        var key: String?
        var lines: [String]          // lyric lines, with [chord] marks
    }

    // MARK: Reading

    static func read(_ url: URL) throws -> Chart {
        if url.pathExtension.lowercased() == "pro" { return try fromProPresenter(url) }
        let text = try TextImport.readText(url)
        var chart = parse(text)
        if chart.key == nil {
            // MultiTracks names files "<song> Chord Chart - D - Chordpro.txt".
            let name = url.deletingPathExtension().lastPathComponent
            if let m = name.range(of: #" - ([A-G][#b]?m?) - "#, options: .regularExpression) {
                chart.key = String(name[m]).trimmingCharacters(in: CharacterSet(charactersIn: " -"))
            }
        }
        return chart
    }

    /// A ProPresenter song's own chords (MultiTracks charts keep them on the
    /// slide words). Slides without chords still give their words, so the
    /// chart lines up with the song as a whole.
    static func fromProPresenter(_ url: URL) throws -> Chart {
        let p = try ProPresenterImport.presentation(from: url)
        var lines: [String] = []
        for g in p.groups {
            for slide in g.slides {
                let text = slide.chords ?? slide.plainText
                lines += text.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            }
        }
        guard lines.contains(where: { $0.contains("[") }) else {
            throw NSError(domain: "ChordChart", code: 1, userInfo: [NSLocalizedDescriptionKey: "\(url.lastPathComponent) has no chords in it."])
        }
        return Chart(key: nil, lines: lines)
    }

    static func parse(_ text: String) -> Chart {
        var key: String?
        var lines: [String] = []
        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            if line.hasPrefix("{") {
                // Directives: {k:D} or {key: D}; the rest (title, comments, sections) carry no lyrics.
                let inner = line.trimmingCharacters(in: CharacterSet(charactersIn: "{}"))
                let parts = inner.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, ["k", "key"].contains(parts[0].lowercased()) { key = parts[1] }
                continue
            }
            if line.hasPrefix("[|") || line.hasPrefix("|") { continue }        // instrumental bar lines
            if line.hasPrefix("#") { continue }
            let plain = stripChords(line)
            if plain.trimmingCharacters(in: .whitespaces).isEmpty { continue }   // a line of chords only
            if !line.contains("[") && isSectionHeading(plain) { continue }
            lines.append(line)
        }
        return Chart(key: key, lines: lines)
    }

    static func stripChords(_ s: String) -> String {
        s.replacingOccurrences(of: #"\[[^\]]*\]"#, with: "", options: .regularExpression)
    }

    static func isSectionHeading(_ s: String) -> Bool {
        let t = s.lowercased().trimmingCharacters(in: .whitespaces.union(.punctuationCharacters))
        if t.hasPrefix("repeat ") { return true }
        return LyricParser.sectionName(s) != nil
            || ["interlude", "instrumental", "turnaround", "refrain"].contains { t.hasPrefix($0) }
    }

    // MARK: Lining up

    struct Result {
        var presentation: Presentation
        var matched: Int
        var total: Int
    }

    /// Gives every slide line that appears in the chart its chords. Matching
    /// ignores case, punctuation and spacing, and a slide line may cover part
    /// of a chart line or run across two. Lines not in the chart keep none.
    static func attach(_ chart: Chart, to p: Presentation) -> Result {
        // The chart as one stream of letters and digits, with the chords
        // that sit before (or after, at a line end) each position.
        var stream: [Character] = []
        var before: [Int: [String]] = [:]
        var after: [Int: [String]] = [:]
        for line in chart.lines {
            var pending: [String] = []
            for seg in segments(line) {
                if let c = seg.chord { pending.append(c) }
                for ch in seg.text {
                    guard let n = norm(ch) else { continue }
                    if !pending.isEmpty { before[stream.count, default: []] += pending; pending = [] }
                    stream.append(n)
                }
            }
            if !pending.isEmpty, !stream.isEmpty { after[stream.count - 1, default: []] += pending }
        }

        var out = p
        var cursor = 0
        var matched = 0, total = 0
        for gi in out.groups.indices {
            for si in out.groups[gi].slides.indices {
                guard let ei = out.groups[gi].slides[si].elements.firstIndex(where: { $0.kind == .text }) else { continue }
                let text = out.groups[gi].slides[si].elements[ei].text
                var marked: [String] = []
                var any = false
                for line in text.components(separatedBy: "\n") {
                    let chars = Array(line)
                    let keyed = chars.enumerated().compactMap { i, c in norm(c).map { ($0, i) } }
                    guard keyed.count >= 3 else { marked.append(line); continue }
                    total += 1
                    let needle = keyed.map(\.0)
                    guard let start = find(needle, in: stream, from: cursor) ?? find(needle, in: stream, from: 0) else {
                        marked.append(line); continue
                    }
                    cursor = start + needle.count
                    matched += 1
                    var result = ""
                    var k = 0
                    for (i, c) in chars.enumerated() {
                        if k < keyed.count, keyed[k].1 == i {
                            for ch in before[start + k] ?? [] { result += "[\(ch)]"; any = true }
                            result.append(c)
                            for ch in after[start + k] ?? [] { result += " [\(ch)]"; any = true }
                            k += 1
                        } else {
                            result.append(c)
                        }
                    }
                    marked.append(result)
                }
                out.groups[gi].slides[si].chords = any ? marked.joined(separator: "\n") : nil
            }
        }
        if let k = chart.key ?? Transpose.guessKey(chart.lines) { out.key = k }
        return Result(presentation: out, matched: matched, total: total)
    }

    private static func norm(_ c: Character) -> Character? {
        guard c.isLetter || c.isNumber else { return nil }
        return Character(c.lowercased())
    }

    private static func find(_ needle: [Character], in hay: [Character], from: Int) -> Int? {
        guard !needle.isEmpty, needle.count <= hay.count, from <= hay.count - needle.count else { return nil }
        var i = from
        while i <= hay.count - needle.count {
            if hay[i] == needle[0] && hay[i..<(i + needle.count)].elementsEqual(needle) { return i }
            i += 1
        }
        return nil
    }

    // MARK: Segments

    struct Segment { var chord: String?; var text: String }

    /// "[G]Amazing [D]grace" -> [(G, "Amazing "), (D, "grace")]
    static func segments(_ line: String) -> [Segment] {
        var out: [Segment] = []
        var chord: String? = nil
        var text = ""
        var i = line.startIndex
        while i < line.endIndex {
            if line[i] == "[", let close = line[i...].firstIndex(of: "]") {
                if chord != nil || !text.isEmpty { out.append(Segment(chord: chord, text: text)) }
                chord = String(line[line.index(after: i)..<close])
                text = ""
                i = line.index(after: close)
            } else {
                text.append(line[i])
                i = line.index(after: i)
            }
        }
        if chord != nil || !text.isEmpty { out.append(Segment(chord: chord, text: text)) }
        return out
    }
}
