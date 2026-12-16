import Foundation

/// Playlists and presentations as one file to take to another Mac.
/// A `.cuescreens` file is a zip of `cuescreens.json` and a `Media` folder
/// with every picture, video and sound they point to. Paths into it are
/// written `cuescreens-bundle:Media/<name>`.
///
/// What goes in: the playlists, every
/// presentation they use, the theme each presentation is drawn with (its own,
/// or the one it inherits from its type), and everything their slide actions
/// need that can travel: presentations, playlists, macros (followed through
/// macros that run macros), overlays, messages, timers and music playlists.
/// Looks, stage layouts, screens and canvases belong to the Mac: they are
/// matched by id or name on import and reported when missing. Only media
/// fields are bundled; text that happens to hold a file path is left alone.
///
/// Importing adds what the library lacks: a presentation already here (by
/// id, then by name) is used as it is, so a song is never doubled, and the
/// playlist's arrangement is found or added on it; each playlist comes in as
/// a new one, numbered when its name is taken. Importing never fires a
/// command, changes the library's type themes, or turns on an output.
enum LibraryBundle {
    static let fileExtension = "cuescreens"
    private static let prefix = "cuescreens-bundle:"

    struct Payload: Codable {
        var version = 2
        var playlists: [Playlist] = []
        var presentations: [Presentation] = []
        var themes: [Theme] = []
        /// Version 2: the theme a presentation that follows its type was drawn with, by presentation id.
        var inheritedThemes: [String: UUID] = [:]
        var macros: [Macro] = []
        var props: [Prop] = []
        var messages: [MessageDef] = []
        var timers: [TimerDef] = []
        var audioPlaylists: [AudioPlaylist] = []
        /// Names of the Mac's own things the actions point at (looks, stage layouts, screens, canvases), by id.
        var names: [String: String] = [:]

        init() {}
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            version = (try? c.decode(Int.self, forKey: .version)) ?? 1
            playlists = c.decodeLossy([Playlist].self, forKey: .playlists) ?? []
            presentations = c.decodeLossy([Presentation].self, forKey: .presentations) ?? []
            themes = c.decodeLossy([Theme].self, forKey: .themes) ?? []
            inheritedThemes = (try? c.decode([String: UUID].self, forKey: .inheritedThemes)) ?? [:]
            macros = c.decodeLossy([Macro].self, forKey: .macros) ?? []
            props = c.decodeLossy([Prop].self, forKey: .props) ?? []
            messages = c.decodeLossy([MessageDef].self, forKey: .messages) ?? []
            timers = c.decodeLossy([TimerDef].self, forKey: .timers) ?? []
            audioPlaylists = c.decodeLossy([AudioPlaylist].self, forKey: .audioPlaylists) ?? []
            names = (try? c.decode([String: String].self, forKey: .names)) ?? [:]
        }
    }

    struct Report {
        var playlists: [String] = []; var added: [String] = []; var reused: [String] = []; var missing: [String] = []
        /// What the operator should look at before the service: commands that could not be pointed at
        /// anything here, sends to other devices, songs brought in as a separate version.
        var notes: [String] = []
    }

    // MARK: Export

    @MainActor
    static func export(playlists: [Playlist], presentations: [Presentation], to dest: URL) throws -> Report {
        let store = Store.shared
        var r = Report()
        var payload = Payload()
        var seen = Set<UUID>()      // everything taken, so a macro that runs itself ends the walk

        func takePlaylist(_ pl: Playlist) {
            guard seen.insert(pl.id).inserted else { return }
            payload.playlists.append(pl)
            for item in pl.items {
                guard case .presentation(let id) = item.kind else { continue }
                if let p = store.presentation(id) { takePresentation(p) }
                else { r.notes.append("\(pl.name): an item's presentation is no longer in the library.") }
            }
        }
        func takePresentation(_ p: Presentation) {
            guard seen.insert(p.id).inserted else { return }
            payload.presentations.append(p)
            for (n, slide) in p.groups.flatMap(\.slides).enumerated() {
                takeActions(slide.actions, at: place(p, n, slide))
            }
        }
        func takeActions(_ actions: [Action], at where_: String) {
            for a in actions {
                switch a {
                case .triggerSlide(let id, _):
                    if let p = store.presentation(id) { takePresentation(p) } else { r.notes.append("\(where_): \(a.title) points at a presentation no longer in the library.") }
                case .triggerPlaylistItem(let id, _, _):
                    if let pl = store.playlist(id) { takePlaylist(pl) } else { r.notes.append("\(where_): \(a.title) points at a playlist no longer in the library.") }
                case .macro(let id):
                    if let m = store.show.macros.first(where: { $0.id == id }) {
                        if seen.insert(m.id).inserted { payload.macros.append(m); takeActions(m.actions, at: "Macro \(m.name)") }
                    } else { r.notes.append("\(where_): Run macro points at a macro no longer in the library.") }
                case .toggleProp(let id):
                    if let x = store.show.props.first(where: { $0.id == id }), seen.insert(id).inserted { payload.props.append(x) }
                case .showMessage(let id, _):
                    if let x = store.show.messages.first(where: { $0.id == id }), seen.insert(id).inserted { payload.messages.append(x) }
                case .startTimer(let id), .stopTimer(let id), .resetTimer(let id):
                    if let x = store.show.timers.first(where: { $0.id == id }), seen.insert(id).inserted { payload.timers.append(x) }
                case .playAudioPlaylist(let id):
                    if let x = store.show.audioPlaylists.first(where: { $0.id == id }), seen.insert(id).inserted { payload.audioPlaylists.append(x) }
                case .setLook(let id):
                    payload.names[id.uuidString] = store.show.looks.first { $0.id == id }?.name
                case .setStageLayout(let screen, let layout):
                    payload.names[layout.uuidString] = store.show.stageLayouts.first { $0.id == layout }?.name
                    if let screen { payload.names[screen.uuidString] = store.show.screens.first { $0.id == screen }?.name }
                case .canvasMedia(let canvas, _):
                    payload.names[canvas.uuidString] = store.canvas(canvas)?.name
                default: break
                }
            }
        }

        playlists.forEach(takePlaylist)
        presentations.forEach(takePresentation)

        // The theme each presentation is drawn with, inherited ones included, so it looks the same there.
        var themes: [Theme] = []
        func takeTheme(_ t: Theme) { if !themes.contains(where: { $0.id == t.id }) { themes.append(t) } }
        for p in payload.presentations {
            if let t = store.theme(p.themeID) { takeTheme(t) }
            if let t = store.theme(p.streamThemeID) { takeTheme(t) }
            if store.theme(p.themeID) == nil {
                let t = store.baseTheme(for: p)
                takeTheme(t)
                payload.inheritedThemes[p.id.uuidString] = t.id
            }
        }
        payload.themes = themes

        let fm = FileManager.default
        let staging = fm.temporaryDirectory.appendingPathComponent("cuescreens-export-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: staging) }
        let mediaDir = staging.appendingPathComponent("Media")
        try fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)

        var copied: [String: String] = [:]        // library path -> name in Media
        var used = Set<String>()
        mapMedia(&payload) { s in
            if let done = copied[s] { return prefix + "Media/" + done }
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: s, isDirectory: &isDir), !isDir.boolValue else {
                if !r.missing.contains(s) { r.missing.append(s) }
                return s
            }
            let src = URL(fileURLWithPath: s)
            var name = src.lastPathComponent
            var n = 2
            while used.contains(name.lowercased()) { name = "\(src.deletingPathExtension().lastPathComponent) \(n).\(src.pathExtension)"; n += 1 }
            guard (try? fm.copyItem(at: src, to: mediaDir.appendingPathComponent(name))) != nil else { r.missing.append(s); return s }
            used.insert(name.lowercased())
            copied[s] = name
            return prefix + "Media/" + name
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(payload).write(to: staging.appendingPathComponent("cuescreens.json"))

        if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--sequesterRsrc", staging.path, dest.path]
        p.standardOutput = Pipe(); p.standardError = Pipe()
        try p.run(); p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw ImportError.unreadable(dest.lastPathComponent) }

        // What the other Mac has to supply itself.
        for p in payload.presentations {
            for (n, slide) in p.groups.flatMap(\.slides).enumerated() {
                for a in slide.actions { if let need = machineNeed(a, payload.names) { r.notes.append("\(place(p, n, slide)): \(need)") } }
            }
        }
        for m in payload.macros {
            for a in m.actions { if let need = machineNeed(a, payload.names) { r.notes.append("Macro \(m.name): \(need)") } }
        }

        r.playlists = payload.playlists.map(\.name)
        r.added = payload.presentations.map(\.name)
        return r
    }

    /// What a command needs from the Mac it runs on, said for the operator; nil when it travels as it is.
    private static func machineNeed(_ a: Action, _ names: [String: String]) -> String? {
        func named(_ id: UUID, _ kind: String) -> String { names[id.uuidString].map { "the \(kind) \($0)" } ?? "a \(kind)" }
        switch a {
        case .setLook(let id): return "Change look needs \(named(id, "look")) on that Mac."
        case .setStageLayout(let screen, let layout):
            return "Stage layout needs \(named(layout, "stage layout"))" + (screen.map { " and \(named($0, "screen"))" } ?? "") + " on that Mac."
        case .canvasMedia(let id, _): return "\(a.title) needs \(named(id, "canvas")) on that Mac."
        case .sendMIDI, .sendTCP, .sendUDP, .sendOSC, .sendRossTalk, .http:
            return "\(a.title) sends to another device; check it reaches the right one there."
        default: return nil
        }
    }

    // MARK: Import

    @MainActor
    static func importFile(_ url: URL) throws -> Report {
        let store = Store.shared
        let fm = FileManager.default
        let tmp = try ImageImport.unzip(url)
        defer { try? fm.removeItem(at: tmp) }
        guard let data = try? Data(contentsOf: tmp.appendingPathComponent("cuescreens.json")),
              var payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            throw ImportError.unreadable(url.lastPathComponent)
        }

        // Its media goes into a folder of its own in the library, made only if there is any.
        var r = Report()
        var dir: URL?
        var placed: [String: String] = [:]
        mapMedia(&payload) { s in
            guard s.hasPrefix(prefix) else { return s }
            if let done = placed[s] { return done }
            let src = tmp.appendingPathComponent(String(s.dropFirst(prefix.count))).standardizedFileURL
            // Only files inside the unpacked bundle, never "../" out of it or through a link (security review).
            let inside = tmp.standardizedFileURL.resolvingSymlinksInPath().path + "/"
            guard src.resolvingSymlinksInPath().path.hasPrefix(inside),
                  (try? src.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else {
                r.missing.append(src.lastPathComponent); return s
            }
            guard fm.fileExists(atPath: src.path) else { r.missing.append(src.lastPathComponent); return s }
            if dir == nil { dir = try? ImageImport.folder(url.deletingPathExtension().lastPathComponent, in: store.mediaDir) }
            guard let dir else { return s }
            let dest = dir.appendingPathComponent(src.lastPathComponent)
            if !fm.fileExists(atPath: dest.path) { try? fm.copyItem(at: src, to: dest) }
            placed[s] = dest.path
            return dest.path
        }

        // Presentations: one already here is used as it is, with the playlist's arrangement found
        // or added on it. When a section the file's song plays is not in the song here, the file's
        // own copy comes in beside it, named apart, and the song here is left alone.
        var names = Set(store.presentations.map { $0.name.lowercased() })
        var pMap: [UUID: UUID] = [:]
        var added: [Presentation] = []
        var sourceOf: [UUID: UUID] = [:]                     // added presentation -> its id in the file
        var arrangementFor: [UUID: [UUID?: UUID?]] = [:]     // file presentation -> file arrangement -> one here
        var changedHere: [UUID: Presentation] = [:]          // songs here that gained an arrangement
        for p in payload.presentations {
            let found = store.presentation(p.id) ?? store.presentations.first { $0.name.caseInsensitiveCompare(p.name) == .orderedSame }
            guard let found else {
                pMap[p.id] = p.id; sourceOf[p.id] = p.id; added.append(p); names.insert(p.name.lowercased()); continue
            }
            var here = changedHere[found.id] ?? found
            // Every order the file plays this song in: its items' arrangements, and the song's own.
            var wanted: Set<UUID?> = [nil]
            for pl in payload.playlists {
                for i in pl.items { if case .presentation(let id) = i.kind, id == p.id { wanted.insert(i.arrangementID) } }
            }
            var resolved: [UUID?: UUID?] = [:]
            var fits = true
            for aid in wanted {
                guard let to = resolveArrangement(p, aid, in: &here) else { fits = false; break }
                resolved.updateValue(to, forKey: aid)
            }
            if fits {
                pMap[p.id] = here.id
                arrangementFor[p.id] = resolved
                let before = changedHere[found.id] ?? found
                for a in here.arrangements where !before.arrangements.contains(where: { $0.id == a.id }) {
                    r.notes.append("\(here.name): added the arrangement \(a.name) so the playlist plays it as planned.")
                }
                if here != before { changedHere[here.id] = here }
                let commands = { (x: Presentation) in x.groups.flatMap(\.slides).flatMap(\.actions) }
                if !commands(p).isEmpty, commands(p) != commands(here) {
                    r.notes.append("\(here.name): the song here is used as it is, so the file's slide commands (\(commands(p).map(\.title).joined(separator: ", "))) did not come in.")
                }
                r.reused.append(p.name)
            } else {
                var copy = p
                copy.id = UUID()
                copy.name = unique("\(p.name) (imported)", taken: names)
                names.insert(copy.name.lowercased())
                pMap[p.id] = copy.id
                sourceOf[copy.id] = p.id
                added.append(copy)
                r.notes.append("\(p.name): the song here does not have every section the playlist plays, so the file's version came in as \(copy.name). The song here is unchanged.")
            }
        }

        // Themes: the presentation's own, or the one it followed there when this library's type
        // theme looks different. This library's type themes never change.
        var themeMap: [UUID: UUID] = [:]
        func themeHere(_ src: UUID) -> UUID? {
            if let done = themeMap[src] { return done }
            guard let t = payload.themes.first(where: { $0.id == src }) else { return nil }
            let id = merge(t, into: \.themes, id: \.id, name: \.name, mapMedia: mapTheme)
            themeMap[src] = id
            return id
        }
        for i in added.indices {
            let src = sourceOf[added[i].id] ?? added[i].id
            if let t = added[i].themeID {
                added[i].themeID = themeHere(t)
                if added[i].themeID == nil { r.notes.append("\(added[i].name): its theme was not in the file; it follows this library's \(added[i].kind.title) theme.") }
            }
            if added[i].themeID == nil, let inherited = payload.inheritedThemes[src.uuidString],
               let t = payload.themes.first(where: { $0.id == inherited }),
               !sameDesign(t, store.baseTheme(for: added[i]), id: \.id, mapMedia: mapTheme) {
                added[i].themeID = themeHere(inherited)
            }
            if let t = added[i].streamThemeID { added[i].streamThemeID = themeHere(t) }
        }

        // What the added presentations' actions reach, and only that, comes in.
        var reach = Set<UUID>()
        func walk(_ actions: [Action]) {
            for a in actions {
                for id in references(a) where reach.insert(id).inserted {
                    if let m = payload.macros.first(where: { $0.id == id }) { walk(m.actions) }
                }
            }
        }
        added.forEach { walk($0.groups.flatMap(\.slides).flatMap(\.actions)) }

        var idMap: [UUID: UUID] = [:]
        for x in payload.timers where reach.contains(x.id) {
            idMap[x.id] = merge(x, into: \.timers, id: \.id, name: \.name, mapMedia: { _, _ in })
        }
        for x in payload.messages where reach.contains(x.id) {
            idMap[x.id] = merge(x, into: \.messages, id: \.id, name: \.name, mapMedia: { _, _ in })
        }
        for x in payload.props where reach.contains(x.id) {
            idMap[x.id] = merge(x, into: \.props, id: \.id, name: \.name, mapMedia: { p, f in for i in p.elements.indices { p.elements[i].mapPaths(f) } })
        }
        for x in payload.audioPlaylists where reach.contains(x.id) {
            idMap[x.id] = merge(x, into: \.audioPlaylists, id: \.id, name: \.name, mapMedia: { p, f in for i in p.tracks.indices { p.tracks[i].mapPaths(f) } })
        }

        // Every playlist gets a new id, so commands that trigger one are pointed at the new one.
        var plMap: [UUID: UUID] = [:]
        for pl in payload.playlists { plMap[pl.id] = UUID() }

        // Macros: one here is used only when it is the same macro and everything it runs is too.
        let macroHere = Dictionary(store.show.macros.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var keep = Set(payload.macros.filter { m in
            reach.contains(m.id) && macroHere[m.id].map { sameDesign(m, $0, id: \.id, mapMedia: mapMacro) } == true
        }.map(\.id))
        var changed = true
        while changed {
            changed = false
            for id in keep {
                guard let m = payload.macros.first(where: { $0.id == id }) else { continue }
                let stays = m.actions.flatMap { references($0) }.allSatisfy { ref in
                    if payload.macros.contains(where: { $0.id == ref }) { return keep.contains(ref) }
                    if let to = idMap[ref] ?? pMap[ref] ?? plMap[ref] { return to == ref }
                    return true
                }
                if !stays { keep.remove(id); changed = true }
            }
        }
        var newMacros: [Macro] = []
        var macroNames = Set(store.show.macros.map { $0.name.lowercased() })
        for m in payload.macros where reach.contains(m.id) {
            if keep.contains(m.id) { idMap[m.id] = m.id; continue }
            var copy = m
            if macroHere[m.id] != nil { copy.id = UUID() }
            copy.name = unique(m.name, taken: macroNames)
            macroNames.insert(copy.name.lowercased())
            idMap[m.id] = copy.id
            newMacros.append(copy)
        }

        // Point every command at what it means here.
        func remap(_ actions: [Action], at where_: String) -> [Action] {
            actions.map { a in
                let (out, note) = remapped(a, pMap: pMap, plMap: plMap, idMap: idMap, names: payload.names)
                if let note { r.notes.append("\(where_): \(note)") }
                return out
            }
        }
        for i in added.indices {
            var n = 0
            for g in added[i].groups.indices {
                for s in added[i].groups[g].slides.indices {
                    let slide = added[i].groups[g].slides[s]
                    added[i].groups[g].slides[s].actions = remap(slide.actions, at: place(added[i], n, slide))
                    n += 1
                }
            }
        }
        for i in newMacros.indices { newMacros[i].actions = remap(newMacros[i].actions, at: "Macro \(newMacros[i].name)") }

        var playlistNames = Set(store.show.playlists.map { $0.name.lowercased() })
        let playlists: [Playlist] = payload.playlists.map { old in
            var pl = old
            pl.id = plMap[old.id] ?? UUID()
            pl.directorSetlistID = nil
            pl.name = unique(old.name, taken: playlistNames)
            playlistNames.insert(pl.name.lowercased())
            pl.items = old.items.compactMap { item in
                var i = item
                i.id = UUID()
                if case .presentation(let id) = item.kind {
                    guard let to = pMap[id] else { return nil }
                    i.kind = .presentation(to)
                    // A song used as it is: the arrangement as found or added on it.
                    if let table = arrangementFor[id] { i.arrangementID = table[item.arrangementID] ?? nil }
                }
                return i
            }
            return pl
        }

        for p in added { store.update(p) }
        for p in changedHere.values { store.update(p) }
        store.editShow { s in
            s.macros += newMacros
            s.playlists += playlists
        }
        r.added = added.map(\.name)
        r.playlists = playlists.map(\.name)
        return r
    }

    // MARK: Arrangements

    /// The groups a presentation plays, in order: the arrangement, else its own, else as written.
    private static func playOrder(_ p: Presentation, _ aid: UUID?) -> [UUID] {
        if let a = p.arrangements.first(where: { $0.id == (aid ?? p.arrangementID) }) { return a.groupIDs }
        return p.groups.map(\.id)
    }

    /// The arrangement on the song here that plays the file's song `src` as it played with `aid`
    /// (nil: as `src` played on its own). `.some(nil)`: the song here already plays that order with
    /// no arrangement chosen; `.some(id)`: an arrangement on it, added to `here` when none matches;
    /// nil: a section the file's song plays is not in the song here.
    private static func resolveArrangement(_ src: Presentation, _ aid: UUID?, in here: inout Presentation) -> UUID?? {
        // Sections match by name, the second "Verse" with the second "Verse".
        func keyed(_ groups: [SlideGroup]) -> [UUID: String] {
            var count: [String: Int] = [:]
            var out: [UUID: String] = [:]
            for g in groups {
                let n = g.name.lowercased().trimmingCharacters(in: .whitespaces)
                out[g.id] = "\(n)#\(count[n, default: 0])"
                count[n, default: 0] += 1
            }
            return out
        }
        let srcKeys = keyed(src.groups)
        let hereByKey = Dictionary(keyed(here.groups).map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        let order = playOrder(src, aid)
        let wanted = order.compactMap { gid -> UUID? in
            if here.id == src.id, here.groups.contains(where: { $0.id == gid }) { return gid }
            return srcKeys[gid].flatMap { hereByKey[$0] }
        }
        guard wanted.count == order.count, !wanted.isEmpty else { return nil }
        if aid == nil, playOrder(here, nil) == wanted { return .some(nil) }
        if let a = here.arrangements.first(where: { $0.id == aid && $0.groupIDs == wanted }) { return .some(a.id) }
        if let a = here.arrangements.first(where: { $0.groupIDs == wanted }) { return .some(a.id) }
        let name = src.arrangements.first { $0.id == (aid ?? src.arrangementID) }?.name ?? "Imported"
        let a = Arrangement(name: unique(name, taken: Set(here.arrangements.map { $0.name.lowercased() })), groupIDs: wanted)
        here.arrangements.append(a)
        return .some(a.id)
    }

    // MARK: References

    /// The library things an action points at that travel in the file.
    private static func references(_ a: Action) -> [UUID] {
        switch a {
        case .triggerSlide(let id, _), .triggerPlaylistItem(let id, _, _), .macro(let id), .toggleProp(let id),
             .showMessage(let id, _), .startTimer(let id), .stopTimer(let id), .resetTimer(let id), .playAudioPlaylist(let id):
            return [id]
        default: return []
        }
    }

    /// An action pointed at this library's things, and what the operator should know about it.
    @MainActor
    private static func remapped(_ a: Action, pMap: [UUID: UUID], plMap: [UUID: UUID], idMap: [UUID: UUID],
                                 names: [String: String]) -> (Action, String?) {
        let store = Store.shared
        let show = store.show
        func missing(_ what: String) -> String { "\(a.title) needs \(what), which is not in this library. It does nothing until it is set." }
        func named(_ id: UUID) -> String? { names[id.uuidString] }
        func find<T>(_ id: UUID, _ list: [T], _ ident: (T) -> UUID, _ name: (T) -> String) -> UUID? {
            if list.contains(where: { ident($0) == id }) { return id }
            guard let n = named(id) else { return nil }
            return list.first { name($0).caseInsensitiveCompare(n) == .orderedSame }.map(ident)
        }
        switch a {
        case .triggerSlide(let id, let i):
            if let to = pMap[id] ?? (store.presentation(id) != nil ? id : nil) { return (.triggerSlide(presentation: to, index: i), nil) }
            return (a, missing("its presentation"))
        case .triggerPlaylistItem(let id, let i, let s):
            if let to = plMap[id] ?? (store.playlist(id) != nil ? id : nil) { return (.triggerPlaylistItem(playlist: to, item: i, slide: s), nil) }
            return (a, missing("its playlist"))
        case .macro(let id):
            if let to = idMap[id] ?? (show.macros.contains { $0.id == id } ? id : nil) { return (.macro(to), nil) }
            return (a, missing("its macro"))
        case .toggleProp(let id):
            if let to = idMap[id] ?? (show.props.contains { $0.id == id } ? id : nil) { return (.toggleProp(to), nil) }
            return (a, missing("its overlay"))
        case .showMessage(let id, let v):
            if let to = idMap[id] ?? (show.messages.contains { $0.id == id } ? id : nil) { return (.showMessage(to, v), nil) }
            return (a, missing("its message"))
        case .startTimer(let id), .stopTimer(let id), .resetTimer(let id):
            guard let to = idMap[id] ?? (show.timers.contains { $0.id == id } ? id : nil) else { return (a, missing("its timer")) }
            if case .startTimer = a { return (.startTimer(to), nil) }
            if case .stopTimer = a { return (.stopTimer(to), nil) }
            return (.resetTimer(to), nil)
        case .playAudioPlaylist(let id):
            if let to = idMap[id] ?? (show.audioPlaylists.contains { $0.id == id } ? id : nil) { return (.playAudioPlaylist(to), nil) }
            return (a, missing("its music"))
        case .setLook(let id):
            if let to = find(id, show.looks, { $0.id }, { $0.name }) { return (.setLook(to), nil) }
            return (a, missing(named(id).map { "the look \($0)" } ?? "a look"))
        case .setStageLayout(let screen, let layout):
            guard let l = find(layout, show.stageLayouts, { $0.id }, { $0.name }) else {
                return (a, missing(named(layout).map { "the stage layout \($0)" } ?? "a stage layout"))
            }
            guard let screen else { return (.setStageLayout(screen: nil, layout: l), nil) }
            guard let s = find(screen, show.screens, { $0.id }, { $0.name }) else {
                return (a, missing(named(screen).map { "the screen \($0)" } ?? "a screen"))
            }
            return (.setStageLayout(screen: s, layout: l), nil)
        case .canvasMedia(let id, let m):
            if let to = find(id, show.canvases, { $0.id }, { $0.name }) { return (.canvasMedia(canvas: to, media: m), nil) }
            return (a, missing(named(id).map { "the canvas \($0)" } ?? "a canvas"))
        case .sendMIDI, .sendTCP, .sendUDP, .sendOSC, .sendRossTalk, .http:
            return (a, "\(a.title) sends to another device; check it reaches the right one here before the service.")
        default:
            return (a, nil)
        }
    }

    // MARK: Merging

    /// Puts `x` in the show unless the same design is already here: the one with its id first,
    /// then any. A different design never takes the place of one here: when its id is taken it
    /// comes in with a new id, named apart. Returns the id to use.
    @MainActor
    private static func merge<T: Codable>(_ x: T, into list: WritableKeyPath<ShowConfig, [T]>, id: WritableKeyPath<T, UUID>,
                                         name: WritableKeyPath<T, String>, mapMedia: (inout T, (String) -> String) -> Void) -> UUID {
        let store = Store.shared
        let here = store.show[keyPath: list]
        if let same = here.first(where: { $0[keyPath: id] == x[keyPath: id] }), sameDesign(x, same, id: id, mapMedia: mapMedia) { return same[keyPath: id] }
        if let same = here.first(where: { sameDesign(x, $0, id: id, mapMedia: mapMedia) }) { return same[keyPath: id] }
        var copy = x
        if here.contains(where: { $0[keyPath: id] == x[keyPath: id] }) { copy[keyPath: id] = UUID() }
        copy[keyPath: name] = unique(x[keyPath: name], taken: Set(here.map { $0[keyPath: name].lowercased() }))
        store.editShow { $0[keyPath: list].append(copy) }
        return copy[keyPath: id]
    }

    /// Two things look and act the same: equal but for their ids and the folders their media sit in.
    private static func sameDesign<T: Codable>(_ a: T, _ b: T, id: WritableKeyPath<T, UUID>, mapMedia: (inout T, (String) -> String) -> Void) -> Bool {
        func normal(_ x: T) -> Data? {
            var x = x
            x[keyPath: id] = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
            mapMedia(&x) { ($0 as NSString).lastPathComponent }
            let e = JSONEncoder(); e.outputFormatting = .sortedKeys
            return try? e.encode(x)
        }
        guard let na = normal(a), let nb = normal(b) else { return false }
        return na == nb
    }

    private static func mapTheme(_ t: inout Theme, _ f: (String) -> String) { t.media.mapPaths(f) }
    private static func mapMacro(_ m: inout Macro, _ f: (String) -> String) { for i in m.actions.indices { m.actions[i].mapPaths(f) } }

    // MARK: Media fields

    /// Changes the path of every media field in the payload, and nothing else.
    private static func mapMedia(_ p: inout Payload, _ f: (String) -> String) {
        for i in p.presentations.indices { p.presentations[i].mapPaths(f) }
        for i in p.themes.indices { p.themes[i].media.mapPaths(f) }
        for i in p.playlists.indices {
            for j in p.playlists[i].items.indices {
                if case .media(var m) = p.playlists[i].items[j].kind { m.mapPaths(f); p.playlists[i].items[j].kind = .media(m) }
            }
        }
        for i in p.macros.indices { mapMacro(&p.macros[i], f) }
        for i in p.props.indices { for j in p.props[i].elements.indices { p.props[i].elements[j].mapPaths(f) } }
        for i in p.audioPlaylists.indices { for j in p.audioPlaylists[i].tracks.indices { p.audioPlaylists[i].tracks[j].mapPaths(f) } }
    }

    // MARK: Helpers

    /// "Song A, slide 3 (Welcome)": where a command lives, for the operator.
    private static func place(_ p: Presentation, _ n: Int, _ s: Slide) -> String {
        "\(p.name), slide \(n + 1)" + (s.label.isEmpty ? "" : " (\(s.label))")
    }

    /// "Sunday", then "Sunday 2", "Sunday 3" while taken.
    static func unique(_ name: String, taken: Set<String>) -> String {
        guard taken.contains(name.lowercased()) else { return name }
        var n = 2
        while taken.contains("\(name) \(n)".lowercased()) { n += 1 }
        return "\(name) \(n)"
    }
}

// The model's media fields, for the bundle. Pictures, videos and sounds only:
// colors, cameras, NDI and windows are not files.
extension MediaRef {
    mutating func mapPaths(_ f: (String) -> String) {
        if [.image, .video, .audio].contains(kind) { path = f(path) }
    }
}

extension Optional where Wrapped == MediaRef {
    mutating func mapPaths(_ f: (String) -> String) {
        guard var m = self else { return }
        m.mapPaths(f)
        self = m
    }
}

extension SlideElement {
    mutating func mapPaths(_ f: (String) -> String) {
        media.mapPaths(f)
        if let p = imagePath { imagePath = f(p) }
        if case .media(var m)? = source { m.mapPaths(f); source = .media(m) }
    }
}

extension Action {
    mutating func mapPaths(_ f: (String) -> String) {
        switch self {
        case .playMedia(var m): m.mapPaths(f); self = .playMedia(m)
        case .canvasMedia(let c, var m): m.mapPaths(f); self = .canvasMedia(canvas: c, media: m)
        default: break
        }
    }
}

extension Slide {
    mutating func mapPaths(_ f: (String) -> String) {
        media.mapPaths(f)
        audio.mapPaths(f)
        for i in elements.indices { elements[i].mapPaths(f) }
        for i in actions.indices { actions[i].mapPaths(f) }
    }
}

extension Presentation {
    mutating func mapPaths(_ f: (String) -> String) {
        for g in groups.indices { for s in groups[g].slides.indices { groups[g].slides[s].mapPaths(f) } }
    }
}
