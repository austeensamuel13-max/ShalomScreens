import Foundation

enum ImportError: LocalizedError {
    case unreadable(String)
    case notAPresentation(String)
    case unsupported(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let s): "Could not read \(s)."
        case .notAPresentation(let s): "\(s) is not a ProPresenter presentation."
        case .unsupported(let s): "\(s) is not a format this app can import."
        }
    }
}

/// Reads ProPresenter 7 `.pro` files (protobuf, decoded from the wire format).
///
/// Field numbers in ProPresenter 7.x to 21.x presentation files:
///
///     Presentation   2 uuid {1 string}, 3 name, 10 selected arrangement {1},
///                    11 arrangements, 12 cue groups, 13 cues, 14 CCLI
///     Arrangement    1 uuid, 2 name, 3 group uuids (repeated {1})
///     CueGroup       1 group {1 uuid, 2 name, 3 color {1 r, 2 g, 3 b, 4 a floats}},
///                    2 cue uuids (repeated {1})
///     CCLI           1 author, 2 artist, 3 song title, 4 publisher,
///                    5 copyright year, 6 song number, 7 display, 8 album
///     Cue            1 uuid, 2 name, 10 actions, 12 enabled
///     Action         1 uuid, 3 label {2 text}, 6 enabled, 9 type
///                    (11 slide, 2 media, 23 macro), 20 media, 23 slide
///     Slide action   23 {2 presentation slide {1 base slide, 2 notes {1 rtf}}}
///     Base slide     1 elements, 6 size {1 w, 2 h}, 7 uuid
///     Slide element  1 graphics element {1 uuid, 2 name, 3 bounds
///                    {1 origin {1 x, 2 y}, 2 size {1 w, 2 h}}, 13 text}
///     Text           3 attributes {1 font {1 name, 2 size, 9 family},
///                    3 color}, 5 rtf, 6 vertical alignment (0 top, 1 middle, 2 bottom)
///     Media action   20 {5 media {2 url {1 absolute, 4 relative {1 root, 2 path}}}}
///
/// Proto3 leaves zero values out, so a missing number reads as 0 and a
/// missing flag as false.
enum ProPresenterImport {
    static func presentation(from url: URL) throws -> Presentation {
        let data: Data
        do { data = try Data(contentsOf: url) } catch { throw ImportError.unreadable(url.lastPathComponent) }
        return try presentation(from: data, url: url)
    }

    /// Every `.pro` file under a folder, in path order, each with its own result.
    static func library(at folder: URL) -> [(URL, Result<Presentation, Error>)] {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                    options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var urls: [URL] = []
        for case let u as URL in e where u.pathExtension.lowercased() == "pro" { urls.append(u) }
        urls.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return urls.map { u in (u, Result { try presentation(from: u) }) }
    }

    static func presentation(from data: Data, url: URL? = nil) throws -> Presentation {
        let fileName = cleanTitle(url?.deletingPathExtension().lastPathComponent ?? "Untitled")
        if data.starts(with: Array("<?xml".utf8)) || data.starts(with: Array("<RVPresentationDocument".utf8)) {
            throw ImportError.unsupported("A ProPresenter 6 file (\(url?.lastPathComponent ?? "XML"))")
        }
        let m = PBMessage(data)
        // A real presentation has a uuid (2) and a name (3), or at least cues.
        guard m.fields.count > 0, m.has(13) || m.has(12) || (m.has(2) && m.string(3) != nil) else {
            throw ImportError.notAPresentation(url?.lastPathComponent ?? "The file")
        }

        var ids = IDMap()
        // ProPresenter's library shows the file name; the stored name is often
        // stale ("Untitled") after a rename.
        let name = url != nil ? fileName : (nonEmpty(m.string(3)) ?? fileName)
        var p = Presentation(name: name)

        // CCLI
        if let c = m.message(14) {
            var info = CCLIInfo()
            info.author = nonEmpty(c.string(1)) ?? nonEmpty(c.string(2)) ?? ""
            info.publisher = c.string(4) ?? ""
            if let y = c.int(5), y > 0 { info.copyrightYear = String(y) }
            if let n = c.int(6), n > 0 { info.songNumber = String(n) }
            p.ccli = info
        }

        // Cues, by uuid
        let media = MediaResolver(presentationURL: url)
        var cues: [(key: String, slide: Slide)] = []
        for (i, c) in m.messages(13).enumerated() {
            let key = c.message(1)?.string(1) ?? "cue-\(i)"
            cues.append((key, slide(from: c, key: key, ids: &ids, media: media)))
        }
        var cueByKey: [String: Slide] = [:]
        for c in cues where cueByKey[c.key] == nil { cueByKey[c.key] = c.slide }

        // Groups, in order, with their cues in order
        var used = Set<String>()
        for (gi, g) in m.messages(12).enumerated() {
            let info = g.message(1)
            let gkey = info?.message(1)?.string(1) ?? "group-\(gi)"
            let gname = nonEmpty(info?.string(2)) ?? "Group \(gi + 1)"
            let color = info?.message(3).flatMap(color(from:)) ?? SlideGroup.defaultColor(for: gname)
            var group = SlideGroup(id: ids.id(gkey), name: gname, color: color)
            for ref in g.messages(2) {
                guard let k = ref.string(1), var s = cueByKey[k] else { continue }
                if used.contains(k) { s.id = UUID() }        // the same cue twice gets its own slide id
                used.insert(k)
                group.slides.append(s)
            }
            p.groups.append(group)
        }
        // Cues no group holds (rare; older files) still come across.
        let loose = cues.filter { !used.contains($0.key) }.map(\.slide)
        if !loose.isEmpty {
            p.groups.append(SlideGroup(name: p.groups.isEmpty ? "Slides" : "Other Slides",
                                       color: SlideGroup.defaultColor(for: ""), slides: loose))
        }

        // Arrangements, by group uuid
        let groupIDs = Set(p.groups.map(\.id))
        for (ai, a) in m.messages(11).enumerated() {
            let akey = a.message(1)?.string(1) ?? "arrangement-\(ai)"
            let refs = a.messages(3).compactMap { $0.string(1) }.compactMap { ids.existing($0) }.filter { groupIDs.contains($0) }
            p.arrangements.append(Arrangement(id: ids.id(akey), name: nonEmpty(a.string(2)) ?? "Arrangement \(ai + 1)",
                                              groupIDs: refs))
        }
        if let sel = m.message(10)?.string(1), let id = ids.existing(sel), p.arrangements.contains(where: { $0.id == id }) {
            p.arrangementID = id
        } else if let first = p.arrangements.first(where: { !$0.groupIDs.isEmpty }) {
            // MultiTracks files carry a "Full" arrangement but select none; sing it, not the file order.
            p.arrangementID = first.id
        }

        p.kind = kind(of: p, url: url)
        p.themeID = nil   // follows its type's theme
        if let url, let d = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate {
            p.modified = d
        }
        return p
    }

    // MARK: Cues

    static func slide(from c: PBMessage, key: String, ids: inout IDMap, media: MediaResolver) -> Slide {
        var s = Slide(id: ids.id(key))
        // Enabled is field 12; proto3 leaves it out when false.
        s.enabled = c.bool(12) ?? false
        let cueName = c.string(2) ?? ""
        var label = ""

        for a in c.messages(10) {
            let type = a.int(9) ?? 0
            if let slide = a.message(23) {
                if label.isEmpty { label = a.message(3)?.string(2) ?? "" }
                if let ps = slide.message(2) {
                    s.elements = elements(from: ps.message(1))
                    s.chords = chords(from: ps.message(1))
                    if let n = ps.message(2)?.data(1) {
                        s.notes = RTF.plainText(n)
                    }
                }
            } else if type == 2 || a.has(20) {
                if s.media == nil, let ref = media.resolve(a.message(20)) { s.media = ref }
            }
        }
        s.label = nonEmpty(label) ?? (s.elements.isEmpty ? cueName : "")
        return s
    }

    static func elements(from base: PBMessage?) -> [SlideElement] {
        guard let base else { return [] }
        let size = base.message(6)
        let sw = positive(size?.double(1)) ?? canvasSize.width
        let sh = positive(size?.double(2)) ?? canvasSize.height
        let sx = canvasSize.width / sw, sy = canvasSize.height / sh
        let scale = min(sx, sy)

        struct Found { var text: String; var box: Box; var style: TextStyle? }
        var found: [Found] = []
        for e in base.messages(1) {
            guard let g = e.message(1), let t = g.message(13), let rtf = t.data(5) else { continue }
            let attributed = RTF.attributed(rtf)
            let text = attributed.map { RTF.text($0) } ?? RTF.plainText(rtf)
            guard !text.isEmpty else { continue }
            let b = g.message(3)
            let box = Box(x: (b?.message(1)?.double(1) ?? 0) * sx,
                          y: (b?.message(1)?.double(2) ?? 0) * sy,
                          w: (positive(b?.message(2)?.double(1)) ?? sw) * sx,
                          h: (positive(b?.message(2)?.double(2)) ?? sh) * sy)
            var style = attributed.flatMap { RTF.style($0, scale: scale) }
            if style != nil {
                // ProPresenter's own attributes name the font even when this Mac lacks it.
                if let font = t.message(3)?.message(1) {
                    if let fam = nonEmpty(font.string(9)) { style!.font = fam }
                    else if let n = nonEmpty(font.string(1)), style!.font == "Helvetica" { style!.font = n }
                    if let n = font.string(1), style!.weight == 400 { style!.weight = RTF.weight(named: n) }
                }
                switch t.int(6) ?? 0 {
                case 0: style!.vAlign = .top
                case 2: style!.vAlign = .bottom
                default: style!.vAlign = .middle
                }
            }
            found.append(Found(text: text, box: box, style: style))
        }
        if found.count == 1 {
            // One block of words follows the theme.
            return [SlideElement(text: found[0].text, box: .safe)]
        }
        return found.map { SlideElement(text: $0.text, box: $0.box, style: $0.style) }
    }

    /// The chords ProPresenter keeps on a slide's words (MultiTracks charts):
    /// text attributes 13 {1 range {1 start, 2 end}, 7 chord}, start counted
    /// in the words' UTF-16 characters (missing when 0). Returned as the words
    /// with [chord] marks, or nil when the slide has none.
    static func chords(from base: PBMessage?) -> String? {
        guard let base else { return nil }
        var parts: [String] = []
        for e in base.messages(1) {
            guard let g = e.message(1), let t = g.message(13), let rtf = t.data(5),
                  let a = RTF.attributed(rtf) else { continue }
            let marks: [(at: Int, chord: String)] = (t.message(3)?.messages(13) ?? []).compactMap { m in
                guard let c = nonEmpty(m.string(7)) else { return nil }
                return (m.message(1)?.int(1) ?? 0, c)
            }
            guard !marks.isEmpty else { continue }
            let ns = a.string as NSString
            var out = ""
            var at = 0
            for m in marks.sorted(by: { $0.at < $1.at }) {
                let to = min(max(m.at, at), ns.length)
                out += ns.substring(with: NSRange(location: at, length: to - at))
                out += "[\(m.chord)]"
                at = to
            }
            out += ns.substring(from: at)
            parts.append(RTF.clean(out))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    // MARK: Helpers

    static func color(from c: PBMessage) -> RGBA? {
        guard !c.fields.isEmpty else { return nil }
        let r = c.double(1) ?? 0, g = c.double(2) ?? 0, b = c.double(3) ?? 0, a = c.double(4) ?? 0
        guard [r, g, b, a].allSatisfy({ $0.isFinite }) else { return nil }
        return RGBA(r: clamp(r), g: clamp(g), b: clamp(b), a: a == 0 ? 1 : clamp(a))
    }

    /// What an imported presentation is. The ProPresenter library it came
    /// from says the most (Songs, Message, Service Elements, Pre-Service,
    /// Lobby, Videos), then its name, then its contents: CCLI details or
    /// song section names make a song; anything else with several slides of
    /// words is a message.
    static func kind(of p: Presentation, url: URL? = nil) -> PresentationKind {
        let name = p.name.lowercased()
        let folder = url?.deletingLastPathComponent().lastPathComponent.lowercased() ?? ""
        if name.contains("announcement") || folder.contains("announcement") { return .announcement }
        if !p.ccli.songNumber.isEmpty || !p.ccli.author.isEmpty { return .song }
        let songLike = !p.groups.filter { LyricParser.sectionName($0.name) != nil || isSectionLike($0.name) }.isEmpty
        if folder.contains("song") || folder.contains("worship") { return songLike || p.groups.count > 1 ? .song : .other }
        if folder.contains("message") || folder.contains("sermon") { return .message }
        let elements = ["loop", "countdown", "bumper", "video", "walk-in", "walk in", "walk-out", "walk out",
                        "closing", "offering", "welcome", "lobby", "pre-service", "post-service", "intro", "outro"]
        if elements.contains(where: { name.contains($0) })
            || ["service elements", "pre-service", "post-service", "lobby", "videos", "media", "elements"].contains(where: { folder.contains($0) }) {
            return songLike ? .song : .other
        }
        if songLike { return .song }
        if name.contains("scripture") || name.contains("reading") { return .scripture }
        return .message
    }

    /// Group names ProPresenter uses that the lyric parser does not know.
    static func isSectionLike(_ name: String) -> Bool {
        let n = name.lowercased().replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "-", with: "")
        return ["verse", "chorus", "prechorus", "bridge", "refrain", "tag", "vamp", "interlude", "turnaround"]
            .contains { n.hasPrefix($0) }
    }

    /// ProPresenter cuts long names at a bracket ("Song Name (Live Version)
    /// [feat"). A bracket or parenthesis left open at the end, and anything
    /// after it, is dropped.
    static func cleanTitle(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        for (open, close) in [("[", "]"), ("(", ")")] {
            if let o = t.range(of: open, options: .backwards), !t[o.upperBound...].contains(close) {
                let cut = t[..<o.lowerBound].trimmingCharacters(in: .whitespaces)
                if !cut.isEmpty { t = cut }
            }
        }
        return t
    }

    static func clamp(_ v: Double) -> Double { min(1, max(0, v)) }
    static func positive(_ v: Double?) -> Double? { v.flatMap { $0 > 0 && $0.isFinite ? $0 : nil } }
    static func nonEmpty(_ s: String?) -> String? {
        guard let t = s?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }
}

/// ProPresenter uuid strings to this app's UUIDs: kept when they parse, made
/// up once when they do not, and the same string always gives the same id.
struct IDMap {
    private var map: [String: UUID] = [:]

    mutating func id(_ key: String) -> UUID {
        if let u = map[key] { return u }
        let u = UUID(uuidString: key) ?? UUID()
        map[key] = u
        return u
    }

    func existing(_ key: String) -> UUID? { map[key] }
}

/// Finds a slide's media file on this Mac. A library copied from another
/// computer carries that computer's absolute paths, so the relative path is
/// tried against every folder ProPresenter measures from.
struct MediaResolver {
    let roots: [URL]

    init(presentationURL: URL?) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var r: [URL] = []
        // The folder that holds this library's "Libraries" folder (a synced or copied workspace).
        if let u = presentationURL {
            var dir = u.deletingLastPathComponent()
            while dir.path != "/" {
                if dir.lastPathComponent == "Libraries" { r.append(dir.deletingLastPathComponent()); break }
                dir = dir.deletingLastPathComponent()
            }
        }
        r.append(home.appendingPathComponent("Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter"))
        r.append(home.appendingPathComponent("Documents/ProPresenter"))
        for sub in ["", "Documents", "Movies", "Pictures", "Music", "Desktop", "Downloads"] {
            r.append(sub.isEmpty ? home : home.appendingPathComponent(sub))
        }
        r.append(URL(fileURLWithPath: "/"))
        roots = r
    }

    func resolve(_ action: PBMessage?) -> MediaRef? {
        guard let media = action?.message(5), let u = media.message(2) else { return nil }
        let fm = FileManager.default
        var candidates: [String] = []
        if let abs = u.string(1) {
            let path = URL(string: abs)?.path ?? abs.removingPercentEncoding ?? abs
            candidates.append(path)
            // /Users/<someone else>/... on this Mac's home
            let parts = path.split(separator: "/", omittingEmptySubsequences: true)
            if parts.count > 2, parts[0] == "Users" {
                candidates.append(fm.homeDirectoryForCurrentUser.path + "/" + parts.dropFirst(2).joined(separator: "/"))
            }
        }
        if let rel = u.message(4)?.string(2), !rel.isEmpty {
            for root in roots { candidates.append(root.appendingPathComponent(rel).path) }
        }
        for c in candidates where !c.isEmpty {
            var dir: ObjCBool = false
            if fm.fileExists(atPath: c, isDirectory: &dir), !dir.boolValue,
               let ref = MediaRef.from(url: URL(fileURLWithPath: c)) {
                return ref
            }
        }
        return nil
    }
}
