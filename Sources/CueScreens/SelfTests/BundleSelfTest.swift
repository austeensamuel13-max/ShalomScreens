// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import AppKit

/// Checks for playlist files and the assistant's song edits.
/// Two runs, each on its own throwaway library (CUESCREENS_LIBRARY), so the import is checked
/// in a library that never held the source:
///
///     CUESCREENS_BUNDLETEST=<dir> CUESCREENS_BUNDLESTEP=source   builds a source library, exports
///         <dir>/service.cuescreens, checks the file, and runs the update_presentation checks.
///     CUESCREENS_BUNDLETEST=<dir> CUESCREENS_BUNDLESTEP=dest     builds a different library, imports it
///         and checks themes, arrangements, dependencies, text and that nothing fired.
///
/// Each writes `<dir>/<step>.json` (every check, plus "failed"), then quits. Nothing is ever performed live.
@MainActor
enum BundleSelfTest {
    static func runIfAsked() {
        let env = ProcessInfo.processInfo.environment
        guard let dirPath = env["CUESCREENS_BUNDLETEST"], let step = env["CUESCREENS_BUNDLESTEP"] else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let dir = URL(fileURLWithPath: dirPath)
            var r: [String: Any] = [:]
            if step == "source" { await source(dir, &r) } else { await dest(dir, &r) }
            r["failed"] = r.filter { ($0.value as? Bool) == false }.map(\.key).sorted()
            if let data = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: dir.appendingPathComponent("\(step).json"))
            }
            Store.shared.saveNow()
            NSApp.terminate(nil)
        }
    }

    // Shared between the runs: the ids and words the source used.
    static let timerID = UUID(uuidString: "7E57B0D1-0000-4000-8000-000000000001")!
    static let notesFile = "speaker-notes.txt"

    static func group(_ name: String, _ lines: [String]) -> SlideGroup {
        SlideGroup(name: name, color: SlideGroup.defaultColor(for: name), slides: lines.map { Slide.text($0) })
    }
    static func names(_ p: Presentation?, arrangement: UUID?) -> [String] {
        guard var p else { return [] }
        if let arrangement { p.arrangementID = arrangement }
        var out: [String] = []
        for s in p.ordered() where s.slideIndex == 0 { out.append(s.group.name) }
        return out
    }

    // MARK: Source library

    static func source(_ dir: URL, _ r: inout [String: Any]) async {
        let store = Store.shared
        let fm = FileManager.default
        func check(_ name: String, _ ok: Bool) { r[name] = ok }

        // A distinctive Song theme with a background picture.
        let picture = dir.appendingPathComponent("theme-bg.png")
        let attached = dir.appendingPathComponent("attached.png")
        let notesPath = dir.appendingPathComponent(notesFile)
        for f in [picture, attached] {
            let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                       hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            try? rep.representation(using: .png, properties: [:])?.write(to: f)
        }
        try? "Pastor's notes".write(to: notesPath, atomically: true, encoding: .utf8)
        var text = TextStyle(); text.font = "Georgia"; text.size = 131; text.color = RGBA(r: 0.9, g: 0.1, b: 0.1)
        let songTheme = Theme(name: "Source Song", text: text, textBox: Box(x: 100, y: 700, w: 1720, h: 300),
                              background: RGBA(r: 0, g: 0, b: 0, a: 0), media: MediaRef(path: picture.path, kind: .image, loop: false))
        store.editShow { $0.themes.append(songTheme) }
        store.setTypeTheme(.song, songTheme.id)

        // Things the slide commands need: a timer, a message, two macros that run each other, two looks.
        let timer = TimerDef(id: timerID, name: "Walk In Countdown", duration: 420)
        let message = MessageDef(name: "Parking", template: "{Car}, please move your car")
        let walkInID = UUID(), innerID = UUID()
        let walkIn = Macro(id: walkInID, name: "Walk In", actions: [.startTimer(timer.id), .showMessage(message.id, ["Car": "Blue van"]), .macro(innerID)])
        let inner = Macro(id: innerID, name: "Inner", actions: [.macro(walkInID), .wait(1)])
        let stream = Look(name: "Stream Only"), lobby = Look(name: "Lobby")
        store.editShow { s in s.timers.append(timer); s.messages.append(message); s.macros += [walkIn, inner]; s.looks += [stream, lobby] }

        // A song that follows the Song theme, with words that hold a real file path, and a picture really attached.
        var fresh = Presentation(name: "Fresh Song", kind: .song, groups: [group("Verse", ["Line one"])])
        fresh.groups[0].slides[0].elements[0].text = "See \(notesPath.path)"
        fresh.groups[0].slides[0].notes = notesPath.path
        fresh.groups[0].slides[0].label = notesPath.path
        var withMedia = Slide.text("Picture slide")
        withMedia.media = MediaRef(path: attached.path, kind: .image, loop: false)
        fresh.groups[0].slides.append(withMedia)
        store.update(fresh)

        // The hymn: Verse, Chorus, Bridge, and a playlist arrangement with repeats.
        var hymn = Presentation(name: "Test Hymn", kind: .song, groups: [group("Verse", ["V1"]), group("Chorus", ["C1", "C2"]), group("Bridge", ["B1"])])
        let (v, c, b) = (hymn.groups[0].id, hymn.groups[1].id, hymn.groups[2].id)
        let full = Arrangement(name: "Full", groupIDs: [v, c, v, c, b, c]), short = Arrangement(name: "Short", groupIDs: [v, c])
        hymn.arrangements = [full, short]
        hymn.arrangementID = short.id
        let kidsPlaylist = Playlist(name: "Kids Test", items: [PlaylistItem(kind: .presentation(hymn.id), arrangementID: short.id)])
        hymn.groups[0].slides[0].actions = [.macro(walkInID), .triggerPlaylistItem(playlist: kidsPlaylist.id, item: 0, slide: 0),
                                            .setLook(stream.id), .setLook(lobby.id),
                                            .sendOSC(host: "192.0.2.10", port: 21600, address: "/test", args: [])]
        store.update(hymn)

        // A song whose copy over there lacks the Tag.
        var partial = Presentation(name: "Partial Song", kind: .song, groups: [group("Verse", ["P1"]), group("Tag", ["T1"])])
        let tagged = Arrangement(name: "Tagged", groupIDs: [partial.groups[0].id, partial.groups[1].id, partial.groups[1].id])
        partial.arrangements = [tagged]
        store.update(partial)

        let sunday = Playlist(name: "Sunday Test", items: [PlaylistItem(kind: .header("Worship")),
                                                            PlaylistItem(kind: .presentation(hymn.id), arrangementID: full.id),
                                                            PlaylistItem(kind: .presentation(partial.id), arrangementID: tagged.id),
                                                            PlaylistItem(kind: .presentation(fresh.id))])
        store.editShow { $0.playlists += [sunday, kidsPlaylist] }

        let file = dir.appendingPathComponent("service.cuescreens")
        do {
            let e = try LibraryBundle.export(playlists: [sunday], presentations: [], to: file)
            check("export missed no media", e.missing.isEmpty)
            check("export names the look the other Mac needs", e.notes.contains { $0.contains("Stream Only") })
            check("export names the OSC send", e.notes.contains { $0.contains("sends to another device") })
            r["export notes"] = e.notes
        } catch { r["export error"] = error.localizedDescription }

        // Look inside the file.
        if let tmp = try? ImageImport.unzip(file),
           let data = try? Data(contentsOf: tmp.appendingPathComponent("cuescreens.json")),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let payload = try? JSONDecoder().decode(LibraryBundle.Payload.self, from: data) {
            let media = (try? fm.contentsOfDirectory(atPath: tmp.appendingPathComponent("Media").path)) ?? []
            r["bundle media"] = media
            check("text path not bundled", !media.contains(notesFile))
            check("attached picture bundled", media.contains("attached.png"))
            check("theme picture bundled", media.contains("theme-bg.png"))
            let f = payload.presentations.first { $0.name == "Fresh Song" }
            let s0 = f?.groups[0].slides[0]
            check("slide text kept exactly", s0?.elements.first?.text == "See \(notesPath.path)")
            check("slide notes kept exactly", s0?.notes == notesPath.path)
            check("slide label kept exactly", s0?.label == notesPath.path)
            check("attached media pointed into the file", f?.groups[0].slides[1].media?.path == "cuescreens-bundle:Media/attached.png")
            check("inherited Song theme in the file", payload.themes.contains { $0.id == songTheme.id } && payload.inheritedThemes[fresh.id.uuidString] == songTheme.id)
            check("dependency playlist in the file", payload.playlists.map(\.name).sorted() == ["Kids Test", "Sunday Test"])
            check("both macros in the file (cycle walked once)", payload.macros.map(\.name).sorted() == ["Inner", "Walk In"])
            check("timer and message in the file", payload.timers.map(\.id) == [timerID] && payload.messages.map(\.id) == [message.id])
            check("file is version 2", (json["version"] as? Int) == 2)
            try? fm.removeItem(at: tmp)
        } else { check("bundle readable", false) }

        // The source's own playing orders, for the other run to compare.
        let expect: [String: Any] = ["full": names(store.presentation(hymn.id), arrangement: full.id),
                                     "short": names(store.presentation(hymn.id), arrangement: short.id),
                                     "tagged": names(store.presentation(partial.id), arrangement: tagged.id),
                                     "notes": notesPath.path]
        if let d = try? JSONSerialization.data(withJSONObject: expect) { try? d.write(to: dir.appendingPathComponent("expect.json")) }
        r["full order"] = expect["full"]

        await assistantEdits(&r)
    }

    // MARK: The assistant's edits (finding 5)

    static func assistantEdits(_ r: inout [String: Any]) async {
        let store = Store.shared
        func check(_ name: String, _ ok: Bool) { r[name] = ok }
        func run(_ input: [String: Any]) async -> AssistantTools.Outcome { await AssistantTools.run("update_presentation", input) { _ in true } }

        var song = Presentation(name: "Typo Song", kind: .song, groups: [group("Verse", ["Amazing grace how sweet teh sound"]), group("Chorus", ["My chains are gone"]), group("Bridge", ["Bridge line"])])
        let (v, c, b) = (song.groups[0].id, song.groups[1].id, song.groups[2].id)
        let one = Arrangement(name: "One", groupIDs: [v, c, v, c, b]), two = Arrangement(name: "Two", groupIDs: [c, v, c])
        song.arrangements = [one, two]; song.arrangementID = one.id
        store.update(song)
        let pl = Playlist(name: "Typo Playlist", items: [PlaylistItem(kind: .presentation(song.id), arrangementID: one.id),
                                                         PlaylistItem(kind: .presentation(song.id), arrangementID: two.id)])
        store.editShow { $0.playlists.append(pl) }
        func groupsInput(_ list: [(String, String)]) -> [[String: Any]] { list.map { ["name": $0.0, "slides": [["text": $0.1]]] } }

        // One word fixed: the groups sent, no arrangement.
        let fix = await run(["presentation": song.id.uuidString, "groups": groupsInput([("Verse", "Amazing grace how sweet the sound"), ("Chorus", "My chains are gone"), ("Bridge", "Bridge line")])])
        var p = store.presentation(song.id)
        check("5 word fix ran", !fix.isError)
        check("5 word fix changed the word", p?.groups[0].slides[0].plainText == "Amazing grace how sweet the sound")
        check("5 word fix kept both arrangements and ids", p?.arrangements.map(\.id) == [one.id, two.id] && p?.arrangementID == one.id)
        check("5 word fix kept arrangement orders", names(p, arrangement: one.id) == ["Verse", "Chorus", "Verse", "Chorus", "Bridge"] && names(p, arrangement: two.id) == ["Chorus", "Verse", "Chorus"])
        check("5 word fix kept playlist choices", store.playlist(pl.id)?.items.map(\.arrangementID) == [one.id, two.id])

        // A group added: arrangements stay, and the tool says the new one is placed nowhere.
        let add = await run(["presentation": song.id.uuidString, "groups": groupsInput([("Verse", "Amazing grace how sweet the sound"), ("Chorus", "My chains are gone"), ("Bridge", "Bridge line"), ("Tag", "Tag line")])])
        p = store.presentation(song.id)
        check("5 add kept arrangements", names(p, arrangement: one.id) == ["Verse", "Chorus", "Verse", "Chorus", "Bridge"] && p?.arrangements.count == 2)
        check("5 add reported the unplaced group", add.text.contains("Tag"))

        // A group renamed where it stands keeps its place in every arrangement.
        _ = await run(["presentation": song.id.uuidString, "groups": groupsInput([("Verse 1", "Amazing grace how sweet the sound"), ("Chorus", "My chains are gone"), ("Bridge", "Bridge line"), ("Tag", "Tag line")])])
        p = store.presentation(song.id)
        check("5 rename kept the group id", p?.groups[0].id == v && p?.groups[0].name == "Verse 1")
        check("5 rename kept arrangement orders", names(p, arrangement: one.id) == ["Verse 1", "Chorus", "Verse 1", "Chorus", "Bridge"])

        // A group removed: it leaves the arrangements, the rest of each order stays.
        let remove = await run(["presentation": song.id.uuidString, "groups": groupsInput([("Verse 1", "Amazing grace how sweet the sound"), ("Chorus", "My chains are gone"), ("Tag", "Tag line")])])
        p = store.presentation(song.id)
        check("5 remove kept the rest of each order", names(p, arrangement: one.id) == ["Verse 1", "Chorus", "Verse 1", "Chorus"] && names(p, arrangement: two.id) == ["Chorus", "Verse 1", "Chorus"])
        check("5 remove reported it", remove.text.contains("Bridge"))
        check("5 remove kept playlist choices", store.playlist(pl.id)?.items.map(\.arrangementID) == [one.id, two.id])

        // A revised arrangement leaves the other saved ones alone.
        _ = await run(["presentation": song.id.uuidString, "arrangement": ["Chorus", "Tag"]])
        p = store.presentation(song.id)
        check("5 new arrangement kept the others", p?.arrangements.map(\.id).prefix(2) == [one.id, two.id] && p?.arrangements.count == 3)

        // Clearing is asked for by name, and playlist items stop pointing at what is gone.
        let clear = await run(["presentation": song.id.uuidString, "clear_arrangements": true])
        p = store.presentation(song.id)
        check("5 clear deleted arrangements", p?.arrangements.isEmpty == true && p?.arrangementID == nil)
        check("5 clear released playlist choices", store.playlist(pl.id)?.items.allSatisfy { $0.arrangementID == nil } == true)
        check("5 clear reported it", clear.text.contains("Deleted every arrangement"))
    }

    // MARK: Destination library

    static func dest(_ dir: URL, _ r: inout [String: Any]) async {
        let store = Store.shared
        let fm = FileManager.default
        func check(_ name: String, _ ok: Bool) { r[name] = ok }
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("expect.json")),
              let expect = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { check("source run first", false); return }

        // A different Song theme, the same hymn made by hand in another order, a Partial Song without its Tag,
        // a timer that happens to share the source timer's id, and a Lobby look of its own.
        var text = TextStyle(); text.font = "Helvetica"; text.size = 60; text.color = RGBA(r: 0.1, g: 0.2, b: 0.9)
        let destTheme = Theme(name: "Dest Song", text: text)
        store.editShow { $0.themes.append(destTheme) }
        store.setTypeTheme(.song, destTheme.id)
        let hymn = Presentation(name: "test hymn", kind: .song, groups: [group("Chorus", ["c"]), group("Verse", ["v"]), group("Bridge", ["b"])])
        store.update(hymn)
        let partial = Presentation(name: "Partial Song", kind: .song, groups: [group("Verse", ["p"])])
        store.update(partial)
        let other = Presentation(name: "Other Song", kind: .song, groups: [group("Verse", ["o"])])
        store.update(other)
        let ownTimer = TimerDef(id: timerID, name: "Walk In Countdown", duration: 60)
        let lobby = Look(name: "Lobby")
        store.editShow { $0.timers.append(ownTimer); $0.looks.append(lobby) }
        let typeThemesBefore = store.show.typeThemes
        let themesBefore = store.show.themes
        let liveBefore = (Live.shared.slide == nil, Live.shared.message == nil, Live.shared.timers.values.contains { $0.running })

        let b: LibraryBundle.Report
        do { b = try LibraryBundle.importFile(dir.appendingPathComponent("service.cuescreens")) }
        catch { r["import error"] = error.localizedDescription; check("import ran", false); return }
        r["import notes"] = b.notes
        r["import added"] = b.added
        r["import reused"] = b.reused

        // 1. Themes.
        let fresh = store.presentations.first { $0.name == "Fresh Song" }
        let freshTheme = fresh.map { store.baseTheme(for: $0) }
        check("1 imported song keeps the source look", freshTheme?.text.font == "Georgia" && freshTheme?.text.size == 131 && freshTheme?.textBox.y == 700)
        check("1 imported song's theme picture is in this library", freshTheme?.media.map { fm.fileExists(atPath: $0.path) && $0.path.hasPrefix(store.mediaDir.path) } == true)
        check("1 type themes unchanged", store.show.typeThemes == typeThemesBefore)
        check("1 existing themes unchanged", themesBefore.allSatisfy { t in store.show.themes.contains(t) })
        check("1 existing songs keep this library's look", store.presentation(other.id).map { store.baseTheme(for: $0).text.font } == "Helvetica"
              && store.presentation(hymn.id).map { store.baseTheme(for: $0).text.font } == "Helvetica")

        // 2. Arrangements on the song already here.
        let sunday = store.show.playlists.first { $0.name == "Sunday Test" }
        let kids = store.show.playlists.first { $0.name == "Kids Test" }
        let hymnItem = sunday?.items.first { if case .presentation(let id) = $0.kind { return id == hymn.id }; return false }
        check("2 hymn reused, not doubled", store.presentations.filter { $0.name.lowercased() == "test hymn" }.count == 1 && hymnItem != nil)
        let hymnNow = store.presentation(hymn.id)
        check("2 hymn plays the planned order with repeats", names(hymnNow, arrangement: hymnItem?.arrangementID) == (expect["full"] as? [String] ?? ["?"]))
        check("2 kids playlist plays its order", names(hymnNow, arrangement: kids?.items.first?.arrangementID) == (expect["short"] as? [String] ?? ["?"]))
        check("2 hymn's sections here unchanged", hymnNow?.groups == hymn.groups && hymnNow?.arrangementID == nil)
        r["hymn order here"] = names(hymnNow, arrangement: hymnItem?.arrangementID)
        let partialItem = sunday?.items.first { if case .presentation(let id) = $0.kind { return store.presentation(id)?.name.hasPrefix("Partial Song") == true }; return false }
        let partialUsed: Presentation? = { if case .presentation(let id)? = partialItem?.kind { return store.presentation(id) }; return nil }()
        check("2 song missing a section comes in as its own version", partialUsed?.name == "Partial Song (imported)")
        check("2 that version plays as planned", names(partialUsed, arrangement: partialItem?.arrangementID) == (expect["tagged"] as? [String] ?? ["?"]))
        check("2 the song here is left alone", store.presentation(partial.id) == partial)
        check("2 conflict reported", b.notes.contains { $0.contains("Partial Song (imported)") })

        // 3. Dependencies. The hymn here is used as it is, so the file's commands stay out and are named.
        let hymnActions = store.presentation(hymn.id)?.groups.flatMap(\.slides).flatMap(\.actions) ?? []
        check("3 reused hymn's own slides untouched", hymnActions.isEmpty)
        check("3 reused hymn's left-out commands reported", b.notes.contains { $0.contains("test hymn") && $0.contains("Run macro") })
        check("3 nothing reached only by the reused hymn came in", !store.show.macros.contains { $0.name == "Walk In" })
        // The file's hymn brought in new, so its commands and everything they need come in.
        try? await importCopyOfHymn(dir, &r, lobby: lobby.id)

        // 4. Text stays text.
        let s0 = fresh?.groups.first?.slides.first
        let notes = expect["notes"] as? String ?? "?"
        check("4 slide text unchanged", s0?.elements.first?.text == "See \(notes)")
        check("4 slide notes unchanged", s0?.notes == notes)
        check("4 slide label unchanged", s0?.label == notes)
        let attached = fresh?.groups.first?.slides.dropFirst().first?.media
        check("4 attached picture landed in this library", attached.map { fm.fileExists(atPath: $0.path) && $0.path.hasPrefix(store.mediaDir.path) } == true)
        check("4 notes file not copied", !(fm.enumerator(atPath: store.mediaDir.path)?.allObjects as? [String] ?? []).contains { $0.hasSuffix(BundleSelfTest.notesFile) })

        // 5. Nothing fired.
        let liveAfter = (Live.shared.slide == nil, Live.shared.message == nil, Live.shared.timers.values.contains { $0.running })
        check("import fired nothing", liveBefore == liveAfter && liveAfter == (true, true, false))
        check("import added no screens or outputs", store.show.screens.allSatisfy { $0.output == .none })
    }

    /// The hymn's slide commands, as they land when the hymn is new here: the same file imported again
    /// with the hymn here renamed out of the way.
    static func importCopyOfHymn(_ dir: URL, _ r: inout [String: Any], lobby: UUID) async throws {
        let store = Store.shared
        func check(_ name: String, _ ok: Bool) { r[name] = ok }
        guard var hymn = store.presentations.first(where: { $0.name.lowercased() == "test hymn" }) else { check("hymn here", false); return }
        hymn.name = "Hymn kept aside"
        store.update(hymn)
        let b = try LibraryBundle.importFile(dir.appendingPathComponent("service.cuescreens"))
        r["second import notes"] = b.notes
        let copy = store.presentations.first { $0.name == "Test Hymn" }
        let actions = copy?.groups.first?.slides.first?.actions ?? []
        r["copied hymn actions"] = actions.map(\.title)
        let walkIn = store.show.macros.first { $0.name == "Walk In" }
        let inner = store.show.macros.first { $0.name == "Inner" }
        let importedTimer = store.show.timers.first { $0.id != timerID && $0.name.hasPrefix("Walk In Countdown") }
        let kids2 = store.show.playlists.first { $0.name == "Kids Test 2" }
        check("3 macros came in", walkIn != nil && inner != nil)
        check("3 colliding timer came in with its own id", importedTimer?.duration == 420)
        check("3 this library's timer unchanged", store.show.timers.first { $0.id == timerID }?.duration == 60)
        check("3 macro starts the imported timer", importedTimer != nil && walkIn?.actions.first == importedTimer.map { .startTimer($0.id) })
        check("3 macro shows the imported message", walkIn.map { m in m.actions.contains { if case .showMessage(let id, _) = $0 { return store.show.messages.contains { $0.id == id && $0.name == "Parking" } }; return false } } == true)
        check("3 macro cycle points at the imported macros", inner != nil && walkIn?.actions.contains(.macro(inner!.id)) == true && inner?.actions.first == .macro(walkIn?.id ?? UUID()))
        check("3 slide runs the imported macro", walkIn != nil && actions.contains(.macro(walkIn!.id)))
        check("3 slide triggers the imported playlist", kids2 != nil && actions.contains(.triggerPlaylistItem(playlist: kids2!.id, item: 0, slide: 0)))
        check("3 Lobby look matched by name", actions.contains(.setLook(lobby)))
        check("3 missing look reported on its slide", b.notes.contains { $0.contains("Test Hymn, slide 1") && $0.contains("Stream Only") })
        check("3 OSC send reported on its slide", b.notes.contains { $0.contains("Test Hymn, slide 1") && $0.contains("sends to another device") })
        check("3 OSC send kept as it was", actions.last == .sendOSC(host: "192.0.2.10", port: 21600, address: "/test", args: []))
        hymn.name = "test hymn"
        store.update(hymn)
    }
}
#endif
