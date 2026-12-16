import Foundation

/// Plain text lyrics, ChordPro and OpenLyrics, each to a Presentation.
enum TextImport {
    /// Picks the importer by extension, then by a look at the contents.
    static func any(url: URL) throws -> Presentation {
        let ext = url.pathExtension.lowercased()
        if ext == "pro" { return try ProPresenterImport.presentation(from: url) }
        if ext == "pro6" { return try ProPresenter6Import.presentation(from: url) }
        if ["pro5", "pro4"].contains(ext) {
            throw ImportError.unsupported("A ProPresenter 5 or older file (\(url.lastPathComponent))")
        }
        if ext == "key" { return try KeynoteImport.presentation(from: url) }
        let text = try readText(url)
        let title = url.deletingPathExtension().lastPathComponent
        switch ext {
        case "cho", "chordpro", "chopro", "crd", "pro7chordpro":
            return withChords(chordPro(text, fallbackTitle: title), text)
        case "xml", "openlyrics":
            return try openLyrics(text, fallbackTitle: title)
        case "txt", "text", "lyrics", "":
            if looksLikeChordPro(text) { return withChords(chordPro(text, fallbackTitle: title), text) }
            return plain(text, title: title)
        default:
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if t.hasPrefix("<") && t.contains("<song") { return try openLyrics(text, fallbackTitle: title) }
            if looksLikeChordPro(text) { return chordPro(text, fallbackTitle: title) }
            throw ImportError.unsupported(url.lastPathComponent)
        }
    }

    /// A song made from a chord chart keeps the chart's chords for the stage.
    static func withChords(_ p: Presentation, _ chart: String) -> Presentation {
        ChordChart.attach(ChordChart.parse(chart), to: p).presentation
    }

    static func readText(_ url: URL) throws -> String {
        guard let data = try? Data(contentsOf: url) else { throw ImportError.unreadable(url.lastPathComponent) }
        if data.contains(0) && !(data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])) {
            throw ImportError.unsupported(url.lastPathComponent)
        }
        for enc in [String.Encoding.utf8, .utf16, .windowsCP1252, .isoLatin1] {
            if let s = String(data: data, encoding: enc) {
                return s.hasPrefix("\u{FEFF}") ? String(s.dropFirst()) : s
            }
        }
        throw ImportError.unreadable(url.lastPathComponent)
    }

    // MARK: Plain text

    /// Lyrics as `LyricParser` reads them. A SongSelect lyrics file (title on the
    /// first line, "CCLI Song #" and the copyright at the end) gives its title
    /// and CCLI details too.
    static func plain(_ text: String, title: String) -> Presentation {
        var lines = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
        var name = title
        var ccli = CCLIInfo()

        if let ci = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("ccli song") }) {
            let footer = lines[ci...].map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            ccli.songNumber = footer[0].filter(\.isNumber)
            for l in footer.dropFirst() {
                let low = l.lowercased()
                if low.hasPrefix("ccli licen") || low.hasPrefix("for use solely") { continue }
                if l.hasPrefix("©") || low.hasPrefix("(c)") || low.hasPrefix("copyright") {
                    var rest = l
                    for pre in ["©", "(c)", "(C)", "Copyright", "copyright"] where rest.hasPrefix(pre) {
                        rest = String(rest.dropFirst(pre.count))
                    }
                    rest = rest.trimmingCharacters(in: .whitespaces)
                    if let y = rest.split(separator: " ").first, y.count == 4, Int(y) != nil {
                        ccli.copyrightYear = String(y)
                        ccli.publisher = rest.dropFirst(4).trimmingCharacters(in: .whitespaces)
                    } else {
                        ccli.publisher = rest
                    }
                } else if ccli.author.isEmpty {
                    ccli.author = l
                }
            }
            lines = Array(lines[..<ci])
            // SongSelect puts the title first, alone above a blank line.
            if let first = lines.firstIndex(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
               LyricParser.sectionName(lines[first]) == nil,
               first + 1 < lines.count, lines[first + 1].trimmingCharacters(in: .whitespaces).isEmpty {
                name = lines[first].trimmingCharacters(in: .whitespaces)
                lines.removeSubrange(0...first)
            }
        }
        var p = Presentation(name: name, kind: .song, groups: LyricParser.parse(lines.joined(separator: "\n")))
        p.ccli = ccli
        p.themeID = nil   // follows its type's theme
        return p
    }

    // MARK: ChordPro

    static func looksLikeChordPro(_ text: String) -> Bool {
        let t = text.lowercased()
        return t.contains("{title:") || t.contains("{t:") || t.contains("{soc") || t.contains("{start_of_")
    }

    /// ChordPro: `{title:}` and friends, chorus and verse blocks, `{c:}`
    /// comments as section names, chords in brackets dropped.
    static func chordPro(_ text: String, fallbackTitle: String) -> Presentation {
        var title = ""
        var ccli = CCLIInfo()
        var out: [String] = []           // LyricParser input
        var inTab = false
        var blockName: String? = nil
        var counts: [String: Int] = [:]

        func startSection(_ name: String) {
            out.append("")
            out.append("[\(name)]")
        }
        func numbered(_ base: String, _ label: String) -> String {
            let l = label.trimmingCharacters(in: .whitespaces)
            if !l.isEmpty { return l }
            counts[base, default: 0] += 1
            return base == "Chorus" || base == "Bridge" ? base : "\(base) \(counts[base]!)"
        }

        for raw in text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") { continue }
            if line.hasPrefix("{") && line.hasSuffix("}") {
                let inner = String(line.dropFirst().dropLast())
                let parts = inner.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                var key = parts[0].lowercased()
                let value = parts.count > 1 ? parts[1] : ""
                // {start_of_verse label="Verse 2"} (ChordPro 6)
                var label = value
                if let r = key.range(of: " ") {
                    let attrs = String(key[r.upperBound...])
                    key = String(key[..<r.lowerBound])
                    let orig = inner.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
                    if let q = orig.range(of: "label=") {
                        label = orig[q.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                    } else if !attrs.isEmpty { label = orig }
                }
                switch key {
                case "title", "t": title = value
                case "artist", "composer", "lyricist", "subtitle", "st", "author":
                    if ccli.author.isEmpty { ccli.author = value }
                case "copyright": ccli.publisher = value
                case "year": ccli.copyrightYear = value
                case "ccli", "ccli_song_number", "ccli song #": ccli.songNumber = value.filter(\.isNumber)
                case "soc", "start_of_chorus":
                    blockName = numbered("Chorus", label); startSection(blockName!)
                case "sov", "start_of_verse":
                    blockName = numbered("Verse", label); startSection(blockName!)
                case "sob", "start_of_bridge":
                    blockName = numbered("Bridge", label); startSection(blockName!)
                case "eoc", "end_of_chorus", "eov", "end_of_verse", "eob", "end_of_bridge":
                    blockName = nil; out.append("")
                case "sot", "start_of_tab", "sog", "start_of_grid": inTab = true
                case "eot", "end_of_tab", "eog", "end_of_grid": inTab = false
                case "c", "comment", "ci", "comment_italic", "cb", "comment_box":
                    let v = value.trimmingCharacters(in: CharacterSet(charactersIn: "[]() "))
                    if !v.isEmpty { startSection(LyricParser.sectionName(v) ?? v) }
                case "chorus":
                    // {chorus} repeats the chorus; LyricParser merges an identical repeat.
                    break
                default: break
                }
                continue
            }
            if inTab { continue }
            let words = stripChords(raw).trimmingCharacters(in: .whitespaces)
            if words.isEmpty && !line.isEmpty { continue }   // a chord-only line
            out.append(words)
        }
        let name = title.isEmpty ? fallbackTitle : title
        var p = Presentation(name: name, kind: .song, groups: LyricParser.parse(out.joined(separator: "\n")))
        p.ccli = ccli
        p.themeID = nil   // follows its type's theme
        return p
    }

    /// "Amazing [G]grace how [C]sweet" to "Amazing grace how sweet".
    static func stripChords(_ s: String) -> String {
        var out = ""
        var depth = 0
        for ch in s {
            if ch == "[" { depth += 1; continue }
            if ch == "]" { depth = max(0, depth - 1); continue }
            if depth == 0 { out.append(ch) }
        }
        while out.contains("  ") { out = out.replacingOccurrences(of: "  ", with: " ") }
        return out
    }

    // MARK: OpenLyrics

    static func openLyrics(_ text: String, fallbackTitle: String) throws -> Presentation {
        guard let data = text.data(using: .utf8) else { throw ImportError.unreadable(fallbackTitle) }
        let reader = OpenLyricsReader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldProcessNamespaces = true
        guard parser.parse() || !reader.verses.isEmpty else { throw ImportError.notAPresentation(fallbackTitle) }
        guard reader.sawSong else { throw ImportError.notAPresentation(fallbackTitle) }

        var p = Presentation(name: reader.title.isEmpty ? fallbackTitle : reader.title, kind: .song)
        p.themeID = nil   // follows its type's theme
        p.ccli.author = reader.authors.joined(separator: ", ")
        p.ccli.songNumber = reader.ccli.filter(\.isNumber)
        let c = reader.copyright.trimmingCharacters(in: .whitespaces)
        if let y = c.split(separator: " ").first, y.count == 4, Int(y) != nil {
            p.ccli.copyrightYear = String(y)
            p.ccli.publisher = c.dropFirst(4).trimmingCharacters(in: .whitespaces)
        } else {
            p.ccli.publisher = c
        }

        var byCode: [String: UUID] = [:]
        for v in reader.verses where byCode[v.code.lowercased()] == nil {
            let name = sectionName(code: v.code)
            let slides = v.slides.map { Slide.text($0) }
            guard !slides.isEmpty else { continue }
            let g = SlideGroup(name: name, color: SlideGroup.defaultColor(for: name), slides: slides)
            byCode[v.code.lowercased()] = g.id
            p.groups.append(g)
        }
        let order = reader.verseOrder.split(whereSeparator: { $0 == " " || $0 == "," }).map { $0.lowercased() }
        let ids = order.compactMap { byCode[$0] ?? byCode[$0 + "1"] }
        if !ids.isEmpty {
            let a = Arrangement(name: "Default", groupIDs: ids)
            p.arrangements = [a]
            p.arrangementID = a.id
        }
        return p
    }

    /// "v1" to "Verse 1", "c" to "Chorus", "p2" to "Pre-Chorus 2".
    static func sectionName(code: String) -> String {
        let c = code.lowercased()
        let letters = String(c.prefix { $0.isLetter })
        let rest = String(c.dropFirst(letters.count))
        let base: String
        switch letters {
        case "v": base = "Verse"
        case "c": base = "Chorus"
        case "p": base = "Pre-Chorus"
        case "b": base = "Bridge"
        case "e": base = "Ending"
        case "i": base = "Intro"
        case "o": base = "Outro"
        case "t": base = "Tag"
        default: return code.capitalized
        }
        let num = rest.filter(\.isNumber)
        if letters == "v" && num.isEmpty { return "Verse 1" }
        return num.isEmpty ? base : "\(base) \(num)"
    }
}

/// Collects an OpenLyrics song: titles, authors, CCLI, verse order, and each
/// verse's `<lines>` as a slide, `<br/>` as a new line, chords and comments dropped.
private final class OpenLyricsReader: NSObject, XMLParserDelegate {
    struct Verse { var code: String; var slides: [String] = [] }
    var sawSong = false
    var title = ""
    var authors: [String] = []
    var copyright = ""
    var ccli = ""
    var verseOrder = ""
    var verses: [Verse] = []

    private var stack: [String] = []
    private var buffer = ""
    private var lines: String? = nil
    private var skipDepth = 0
    private var verseLang: String? = nil
    private var firstLang: String? = nil
    private var skippingVerse = false

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes: [String: String] = [:]) {
        stack.append(name)
        buffer = ""
        switch name {
        case "song": sawSong = true
        case "verse" where stack.contains("lyrics"):
            let lang = attributes["lang"]
            if firstLang == nil { firstLang = lang }
            skippingVerse = lang != nil && firstLang != nil && lang != firstLang
            if !skippingVerse { verses.append(Verse(code: attributes["name"] ?? "v\(verses.count + 1)")) }
        case "lines" where stack.contains("verse"):
            lines = ""
        case "br":
            if lines != nil { lines! += "\n" }
        case "comment":
            if lines != nil { skipDepth += 1 }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if lines != nil {
            // Source line breaks are layout; only <br/> (or <line>) breaks a line.
            if skipDepth == 0 { lines! += string.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " ") }
        } else {
            buffer += string
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        defer { stack.removeLast() }
        let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch name {
        case "title" where stack.contains("titles"):
            if title.isEmpty { title = value }
        case "author" where stack.contains("authors"):
            if !value.isEmpty { authors.append(value) }
        case "copyright": copyright = value
        case "ccliNo": ccli = value
        case "verseOrder": verseOrder = value
        case "comment" where lines != nil:
            skipDepth = max(0, skipDepth - 1)
        case "line" where lines != nil:
            lines! += "\n"             // OpenLyrics 0.8
        case "lines" where lines != nil:
            let t = lines!.components(separatedBy: "\n")
                .map { $0.split(separator: " ", omittingEmptySubsequences: true).joined(separator: " ") }
                .joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !skippingVerse, !t.isEmpty, !verses.isEmpty { verses[verses.count - 1].slides.append(t) }
            lines = nil
        default: break
        }
        buffer = ""
    }
}
