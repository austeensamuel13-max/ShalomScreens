import Foundation

/// Director's setlists as CueScreens services. Director owns the set: its show feed carries every
/// setlist and song, and each setlist becomes a playlist here, kept in step as Director's changes. Only the
/// worship block is Director's (the items after the "Worship" header, up to the next header): pre-service,
/// message and response items added here are never touched.
///
/// A Director song finds its presentation by, in order: the presentation Director's Song settings link to, its
/// CCLI number (the number MultiTracks, SongSelect and Planning Center all carry), then its title. A song with no
/// presentation here is a placeholder named for it, so the gap shows in the service.
@MainActor
enum ServiceSync {
    static let header = "Worship"
    static let orphanSuffix = " (not in Director)"
    static var knownSongs: [String: [String: Any]] = [:]
    static var lastSetlists: [[String: Any]] = []

    /// Director owns the set: a Worship section changed here goes back to Director's order on the
    /// next tick. Cheap when nothing changed (nothing is written).
    static func reapply() {
        guard !lastSetlists.isEmpty else { return }
        apply(setlists: lastSetlists, songs: knownSongs)
    }

    /// One snapshot from Director: its setlists and songs as Director encodes them.
    static var selected: UUID?
    private static var lastWanted: [UUID: [PlaylistItemKind]] = [:]

    /// A new service starts as a copy of the last one (nothing to rebuild each week): every section
    /// but Worship, which Director fills. The last one is the latest dated service with a Worship section.
    private static func fromLastWeek(name: String, date: Date?) -> Playlist {
        var pl = Playlist(name: name, date: date)
        let hasWorship: (Playlist) -> Bool = { p in p.items.contains { if case .header(let t) = $0.kind { return t.caseInsensitiveCompare(header) == .orderedSame }; return false } }
        // Last week's: the latest service before this one (A6: the latest of all can be one planned ahead).
        // A service named "Template" is the base when there is one (A6: the latest before can be unrelated).
        if let t = Store.shared.show.playlists.first(where: { $0.name.caseInsensitiveCompare("Template") == .orderedSame }) {
            let block = Set(worshipBlock(t).map(\.id))
            pl.items = t.items.filter { !block.contains($0.id) }.map { var it = $0; it.id = UUID(); return it }
            if !hasWorship(t) { pl.items.append(PlaylistItem(kind: .header(header), color: RGBA(hex: "#2F5D9C"))) }
            return pl
        }
        let services = Store.shared.show.playlists.filter { $0.date != nil && hasWorship($0) }
        let before = services.filter { $0.date! < (date ?? Date()) }
        guard let base = (before.isEmpty ? services : before).max(by: { $0.date! < $1.date! }) else { return pl }
        let block = Set(worshipBlock(base).map(\.id))
        pl.items = base.items.filter { !block.contains($0.id) }.map { var it = $0; it.id = UUID(); return it }
        return pl
    }
    static var loaded: String?
    static var loadedItem: String?
    private static var lastSelected: UUID?

    static func apply(setlists: [[String: Any]], songs: [String: [String: Any]]) {
        lastSetlists = setlists; knownSongs = songs
        defer { followSelection(setlists: setlists, songs: songs) }
        guard Store.shared.show.control.syncServicesWithDirector else { return }
        // A setlist Director no longer has lets go of its service, so a new setlist of that name takes it over
        // instead of making a second service with the same name (found: delete and remake "Sunday").
        let live = Set(setlists.compactMap { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) })
        if !setlists.isEmpty, Store.shared.show.playlists.contains(where: { $0.directorSetlistID.map { !live.contains($0) } ?? false }) {
            Store.shared.editShow { sh in
                for i in sh.playlists.indices where sh.playlists[i].directorSetlistID.map({ !live.contains($0) }) ?? false {
                    sh.playlists[i].directorSetlistID = nil
                    // Said in its name, so an operator sees it is no longer Director's (A2). Nothing is deleted.
                    if !sh.playlists[i].name.hasSuffix(orphanSuffix) { sh.playlists[i].name += orphanSuffix }
                }
            }
        }
        for l in setlists {
            guard let idText = l["id"] as? String, let id = UUID(uuidString: idText),
                  let name = (l["name"] as? String)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { continue }
            let items = (l["items"] as? [[String: Any]] ?? []).compactMap { $0["songID"] as? String }.compactMap { songs[$0] }
            knownSongs = songs
            let date = (l["date"] as? Double).map { Date(timeIntervalSinceReferenceDate: $0) }
            sync(setlistID: id, name: name, date: date, songs: items)
        }
    }

    private static func sync(setlistID: UUID, name: String, date: Date?, songs: [[String: Any]]) {
        let store = Store.shared
        func kinds() -> [PlaylistItemKind] {
            songs.map { s in
                if let p = presentation(for: s) { return .presentation(p) }
                return .placeholder("\(s["title"] as? String ?? "Song") (no slides yet)")
            }
        }
        var wanted = kinds()
        var pl = store.show.playlists.first { $0.directorSetlistID == setlistID }
            ?? store.show.playlists.first { $0.directorSetlistID == nil && $0.name.caseInsensitiveCompare(name) == .orderedSame }
            ?? store.show.playlists.first { $0.directorSetlistID == nil && $0.name.caseInsensitiveCompare(name + orphanSuffix) == .orderedSame }
            ?? fromLastWeek(name: name, date: date)
        let before = pl
        pl.directorSetlistID = setlistID
        pl.name = name                           // a taken-over "(not in Director)" service gets its name back
        if pl.date == nil { pl.date = date }

        // The worship block: after the Worship header to the next header, or a new block at the end.
        let isHeader: (PlaylistItem) -> Bool = { if case .header = $0.kind { return true }; return false }
        let start: Int
        if let h = pl.items.firstIndex(where: { if case .header(let t) = $0.kind { return t.caseInsensitiveCompare(header) == .orderedSame }; return false }) {
            start = h + 1
        } else {
            pl.items.append(PlaylistItem(kind: .header(header), color: RGBA(hex: "#2F5D9C")))
            start = pl.items.count
        }
        let end = pl.items[start...].firstIndex(where: isHeader) ?? pl.items.count
        // The operator dropped slides on a placeholder (or swapped a song's slides): that Director song uses those
        // slides from now on, here and in every service. Director still decides which songs and their order.
        var old = Array(pl.items[start..<end])
        if let last = lastWanted[setlistID], last.count == old.count, last.count == songs.count {
            var learned = false
            for (i, k) in last.enumerated() where k != old[i].kind {
                // Only slides put where a placeholder was teach a link. Songs moved around inside Worship are just
                // put back in Director's order (A6: learning from a reorder cross-linked two songs for good).
                guard case .placeholder = k, case .presentation(let pid) = old[i].kind,
                      !old.contains(where: { $0.kind == .presentation(pid) && $0.id != old[i].id }),
                      !last.contains(.presentation(pid)), let sid = songs[i]["id"] as? String else { continue }
                store.editShow { $0.directorLinks[sid] = pid }
                learned = true
                Live.shared.log("Churchfront Tracks: \(songs[i]["title"] as? String ?? "song") uses \(store.presentation(pid)?.name ?? "these slides") from now on")
            }
            // Once, then on with the songs as they are now (A6: calling sync again saw the same block and
            // learned again forever, a stack overflow on every drop).
            // A placeholder put back where learned slides were forgets that link (A6 R3: a wrong drop could not be undone).
            for (i, k) in last.enumerated() where k != old[i].kind {
                guard case .presentation = k, case .placeholder = old[i].kind, let sid = songs[i]["id"] as? String,
                      store.show.directorLinks[sid] != nil else { continue }
                store.editShow { $0.directorLinks[sid] = nil }
                learned = true
                Live.shared.log("Churchfront Tracks: \(songs[i]["title"] as? String ?? "song") no longer uses those slides")
            }
            if learned { wanted = kinds() }
        }
        let block: [PlaylistItem] = wanted.map { k in
            if let i = old.firstIndex(where: { $0.kind == k }) { return old.remove(at: i) }
            return PlaylistItem(kind: k)
        }
        // Versions of one song share slides: each shows Director's title, so an operator can tell them apart (A4).
        var labelled = block
        for (i, s) in songs.enumerated() where i < labelled.count {
            guard case .presentation(let pid) = labelled[i].kind, let title = s["title"] as? String,
                  let p = store.presentation(pid) else { labelled[i].label = nil; continue }
            // Compared with brackets kept: "King of Kings (Living Room)" is a different version of King of Kings.
            let plain: (String) -> String = { $0.lowercased().filter { $0.isLetter || $0.isNumber } }
            labelled[i].label = plain(title) == plain(p.name) ? nil : title
        }
        pl.items.replaceSubrange(start..<end, with: labelled)
        lastWanted[setlistID] = wanted
        guard pl != before else { return }
        let saved = pl
        store.editShow { sh in
            if let i = sh.playlists.firstIndex(where: { $0.id == saved.id }) { sh.playlists[i] = saved } else { sh.playlists.append(saved) }
        }
        Live.shared.log("Churchfront Tracks: \(saved.name) has \(block.count) songs" + (wanted.contains { if case .placeholder = $0 { return true }; return false } ? ", some without slides" : ""))
    }

    /// The setlist chosen in Director is the service here (nothing to pick in CueScreens), and its songs'
    /// stage keys are the keys Director will play them in. The loaded song keeps the key Director is playing it in
    /// (DirectorFeed), which differs after a transpose made mid-song until the song is loaded again.
    private static func followSelection(setlists: [[String: Any]], songs: [String: [String: Any]]) {
        guard Store.shared.show.control.syncServicesWithDirector, let sel = selected,
              let l = setlists.first(where: { ($0["id"] as? String).flatMap(UUID.init(uuidString:)) == sel }),
              let pl = Store.shared.show.playlists.first(where: { $0.directorSetlistID == sel }) else { return }
        Store.shared.directorPlaylistID = pl.id
        if lastSelected != sel {
            lastSelected = sel
            UIState.shared.playlistID = pl.id
            Live.shared.log("Churchfront Tracks: \(pl.name) is the service")
        }
        // One key per presentation: the next time it comes up after the loaded item (else its first time in the set),
        // written only when it changes (A1: a song in the set twice in two keys flipped and saved every 2 s).
        let items = l["items"] as? [[String: Any]] ?? []
        let after = items.firstIndex { ($0["id"] as? String) == loadedItem }.map { $0 + 1 } ?? 0
        var keyFor: [UUID: String] = [:]
        // The loaded song's slides take the key it is playing in (DirectorFeed), whichever other version or repeat
        // of it is in the set (A4: the other version's key overwrote it).
        let loadedPresentation = loaded.flatMap { songs[$0] }.flatMap { presentation(for: $0) }
        if let lp = loadedPresentation { keyFor[lp] = "" }
        for item in Array(items[min(after, items.count)...]) + Array(items[..<min(after, items.count)]) {
            guard let sid = item["songID"] as? String, sid != loaded, let s = songs[sid], let pid = presentation(for: s),
                  keyFor[pid] == nil, let base = s["originalKey"] as? String, let pc = Transpose.pitch(base) else { continue }
            let t = (item["transpose"] as? Int) ?? (s["transpose"] as? Int) ?? 0
            keyFor[pid] = Transpose.keys[((pc + t) % 12 + 12) % 12]
        }
        for (pid, key) in keyFor where !key.isEmpty {
            guard var p = Store.shared.presentation(pid), p.playKey != key else { continue }
            p.playKey = key
            Store.shared.update(p)
        }
    }

    /// A Director song's presentation here: Director's link, then CCLI number, then title.
    static func presentation(for s: [String: Any]) -> UUID? {
        let store = Store.shared
        if let sid = s["id"] as? String, let u = store.show.directorLinks[sid], store.presentation(u) != nil { return u }
        for key in ["ppUUID", "ppPresentation"] {
            guard let v = (s[key] as? String)?.trimmingCharacters(in: .whitespaces), !v.isEmpty else { continue }
            if let u = UUID(uuidString: v), store.presentation(u) != nil { return u }
            if let p = store.presentations.first(where: { $0.name.caseInsensitiveCompare(v) == .orderedSame }) { return p.id }
        }
        if let n = ccli(s["ccliNumber"]), let p = store.presentations.first(where: { $0.kind == .song && ccli($0.ccli.songNumber) == n }) { return p.id }
        if let t = s["title"] as? String {
            let want = ChordCharts.loose(t)
            if let p = store.presentations.first(where: { $0.kind == .song && ChordCharts.loose($0.name) == want }) { return p.id }
        }
        return nil
    }

    /// A CCLI number as digits only ("CCLI #7068424" and "7068424" are the same song).
    static func ccli(_ v: Any?) -> String? {
        let raw = (v as? String) ?? (v as? Int).map(String.init) ?? ""
        let digits = raw.filter(\.isNumber)
        return digits.isEmpty ? nil : digits
    }

    static func worshipBlock(_ pl: Playlist) -> [PlaylistItem] {
        guard let h = pl.items.firstIndex(where: { if case .header(let t) = $0.kind { return t.caseInsensitiveCompare(header) == .orderedSame }; return false }) else { return [] }
        let rest = pl.items[(h + 1)...]
        let end = rest.firstIndex(where: { if case .header = $0.kind { return true }; return false }) ?? pl.items.count
        return Array(pl.items[(h + 1)..<end])
    }
}
