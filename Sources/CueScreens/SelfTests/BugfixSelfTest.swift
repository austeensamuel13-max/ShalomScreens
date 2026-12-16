// Development self-tests: compiled into debug builds only, never into a release.
#if DEBUG
import Foundation
import AppKit
import CoreImage
import AVFoundation
import Network

/// Regression checks: CUESCREENS_BUGFIXTEST=<report.json> (or 1, which
/// writes bugfix-report.json in the library) on a throwaway library (CUESCREENS_LIBRARY). Writes every
/// check as true or false plus "failed" (the names of the false ones), then quits.
@MainActor
enum BugfixSelfTest {
    static func runIfAsked() {
        guard let arg = ProcessInfo.processInfo.environment["CUESCREENS_BUGFIXTEST"] else { return }
        let out = arg == "1" ? Store.shared.root.appendingPathComponent("bugfix-report.json").path : arg
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            var r: [String: Any] = [:]
            func check(_ name: String, _ ok: Bool) { r[name] = ok }
            await cuesFollowEdits(check)
            await playlistReorder(check)
            await clearStopsRuns(check)
            httpQuery(check)
            clearMediaKeepsAudio(check)
            lenientDecoding(check)
            replaceByName(check)
            storeFailures(check)
            await usageTest1018(check)
            slideMoves(check)
            namedFiles(check)
            backupsAndMedia(check)
            libraryLocation(check)
            songsWordsOnly(check)
            canvasHold(check)
            vocalFollower(check)
            renameInPlace(check)
            await softLoops(check)
            playheads(check)
            await stillFrames(check)
            editModeChanges(check)
            await securityGuards(check)
            await compatibility(check)
            r["failed"] = r.filter { ($0.value as? Bool) == false }.map(\.key).sorted()
            Store.shared.saveNow()
            if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
                try? d.write(to: URL(fileURLWithPath: out))
            }
            NSApp.terminate(nil)
        }
    }

    private static func slide(_ s: String) -> Slide { .text(s) }

    // Bug 1: the live cue stays on its slide when the presentation changes.
    private static func cuesFollowEdits(_ check: (String, Bool) -> Void) async {
        let store = Store.shared, live = Live.shared
        let s1 = slide("one"), s2 = slide("two"), s3 = slide("three"), s4 = slide("four")
        let a = SlideGroup(name: "Verse", color: .white, slides: [s1, s2])
        let b = SlideGroup(name: "Chorus", color: .white, slides: [s3])
        let c = SlideGroup(name: "Bridge", color: .white, slides: [s4])
        var p = Presentation(name: "Bugfix Song", kind: .song, groups: [a, b, c])
        store.update(p)
        live.perform(.triggerSlide(presentation: p.id, index: 3), source: "test")
        check("1.liveOnFour", live.currentSlide?.slide.id == s4.id)

        // A slide pasted before it moves it one later: the screens stay on "four".
        p.groups[0].slides.insert(slide("zero"), at: 0)
        store.update(p)
        check("1.pasteBefore.index", live.slide?.index == 4)
        check("1.pasteBefore.sameSlide", live.currentSlide?.slide.id == s4.id)

        // An arrangement putting the bridge first.
        let arr = Arrangement(name: "Bridge first", groupIDs: [c.id, a.id, b.id])
        p.arrangements = [arr]; p.arrangementID = arr.id
        store.update(p)
        check("1.arrangement.sameSlide", live.currentSlide?.slide.id == s4.id && live.slide?.index == 0)

        // A repeated group: the second Verse stays the second one when a slide is added to the chorus.
        let rep = Arrangement(name: "Repeat", groupIDs: [a.id, b.id, a.id])
        p.arrangements = [rep]; p.arrangementID = rep.id
        store.update(p)
        // Order: zero one two three zero one two; trigger the second "one" (index 5).
        live.perform(.triggerSlide(presentation: p.id, index: 5), source: "test")
        p.groups[1].slides.append(slide("three b"))
        store.update(p)
        let occ = store.presentation(p.id)?.occurrence(at: live.slide?.index ?? -1)
        check("1.repeat.secondOccurrence", live.currentSlide?.slide.id == s1.id && occ?.1 == 1 && live.slide?.index == 6)

        // The live slide deleted: the screens stay up (clamped), never blank.
        p.arrangementID = nil; p.arrangements = []
        store.update(p)
        live.perform(.triggerSlide(presentation: p.id, index: 5), source: "test")   // "four", the last
        p.groups[2].slides.removeAll()
        store.update(p)
        check("1.deleted.stillShowing", live.currentSlide != nil)
        live.perform(.clear(.slide), source: "test")
    }

    // Bug 2: playlist item indexes follow their item when the playlist is reordered.
    private static func playlistReorder(_ check: (String, Bool) -> Void) async {
        let store = Store.shared, live = Live.shared, ui = UIState.shared
        let songs = (0..<3).map { i in Presentation(name: "Reorder \(i)", kind: .song, groups: [SlideGroup(name: "V", color: .white, slides: [slide("r\(i)")])]) }
        songs.forEach { store.update($0) }
        let pl = Playlist(name: "Bugfix Reorder", items: songs.map { PlaylistItem(kind: .presentation($0.id)) })
        store.editShow { $0.playlists.append(pl) }
        ui.playlistID = pl.id; ui.itemIndex = 2
        live.perform(.triggerPlaylistItem(playlist: pl.id, item: 2, slide: 0), source: "test")
        check("2.liveOnItem2", live.slide?.itemIndex == 2)
        store.editShow { s in
            if let i = s.playlists.firstIndex(where: { $0.id == pl.id }) { s.playlists[i].items.move(fromOffsets: IndexSet(integer: 2), toOffset: 0) }
        }
        check("2.live.followsItem", live.slide?.itemIndex == 0 && live.slide?.presentationID == songs[2].id)
        check("2.ui.followsItem", ui.itemIndex == 0)
        check("2.focus.followsItem", live.focusItemIndex == 0)
        // Next goes on from the item's new place: item 1 (song 0).
        live.perform(.next, source: "test")
        check("2.next.fromNewPlace", live.slide?.itemIndex == 1 && live.slide?.presentationID == songs[0].id)
        live.perform(.clear(.slide), source: "test")
    }

    // Bug 3: Clear all stops a macro still waiting.
    private static func clearStopsRuns(_ check: (String, Bool) -> Void) async {
        let live = Live.shared
        live.perform(.hideStageMessage, source: "test")
        live.run([.wait(0.4), .stageMessage("late")])
        live.perform(.clearAll, source: "test")
        try? await Task.sleep(nanoseconds: 900_000_000)
        check("3.clearAll.stopsWaitingMacro", live.stageMessage == nil)

        live.run([.wait(0.3), .stageMessage("late logo")])
        live.perform(.clearToLogo, source: "test")
        try? await Task.sleep(nanoseconds: 700_000_000)
        check("3.clearToLogo.stopsWaitingMacro", live.stageMessage == nil)

        // A macro that clears goes on with its own next steps.
        live.run([.clearAll, .wait(0.2), .stageMessage("after")])
        try? await Task.sleep(nanoseconds: 600_000_000)
        check("3.selfClearingMacro.continues", live.stageMessage == "after")

        // An ordinary macro still runs to the end.
        live.run([.wait(0.2), .stageMessage("done")])
        try? await Task.sleep(nanoseconds: 600_000_000)
        check("3.ordinaryMacro.runs", live.stageMessage == "done")
        live.perform(.hideStageMessage, source: "test")
    }

    // Bug 5: "?=" and other empty pairs in a query.
    private static func httpQuery(_ check: (String, Bool) -> Void) {
        for (name, target) in [("5.equalsOnly", "/api/x?="), ("5.mixed", "/api/x?=&a=1&=b&c&&d=%20e"), ("5.ampOnly", "/v1/status?&")] {
            let raw = Data("GET \(target) HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
            if case .complete(let req) = HTTPServer.parse(raw) {
                if name == "5.mixed" { check(name, req.query["a"] == "1" && req.query["c"] == "" && req.query["d"] == " e" && req.query[""] == nil) }
                else { check(name, req.query.isEmpty) }
            } else { check(name, false) }
        }
    }

    // Bug 10: clearing media leaves the music; "clear audio" is Stop music only.
    private static func clearMediaKeepsAudio(_ check: (String, Bool) -> Void) {
        let live = Live.shared
        check("10.parse.clearAudio", CommandParser.parse("clear audio") == [.stopAudio])
        check("10.parse.clearMusic", CommandParser.parse("clear music") == [.stopAudio])
        check("10.parse.clearMedia", CommandParser.parse("clear media") == [.clear(.media)])
        live.audio = MediaRef(path: "/tmp/cs-bugfix-none.mp3", kind: .audio, loop: false)   // a stand-in: nothing plays
        live.perform(.clear(.media), source: "test")
        check("10.clearMedia.keepsAudio", live.audio != nil)
        live.perform(.stopAudio, source: "test")
        check("10.stopAudio.stops", live.audio == nil)
    }

    // Bug 14: lenient decoders, and lists that skip only the bad entry.
    private static func lenientDecoding(_ check: (String, Bool) -> Void) {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let pid = UUID().uuidString, gid = UUID().uuidString
        let show = """
        {
          "playlists": [
            {"name": "Good", "items": [
              {"kind": {"presentation": {"_0": "\(pid)"}}},
              {"kind": {"hologram": {"_0": "x"}}},
              {"id": "\(UUID().uuidString)", "kind": {"header": {"_0": "Worship"}}, "color": {"r": 1, "g": 0, "b": 0}}
            ]},
            {"items": "not a list"},
            42
          ],
          "macros": [
            {"name": "Mixed", "actions": [{"clearAll": {}}, {"teleport": {}}, {"stageMessage": {"_0": "hi"}}]},
            {"actions": []}
          ],
          "screens": [{"name": "Front", "output": {"hologram": {}}}, {"name": "Side", "role": "stage"}],
          "looks": [{"name": "Stream", "screens": []}, {}],
          "timers": [{"name": "Walk in", "duration": 600}],
          "messages": [{"name": "Kids", "template": "{Name}"}],
          "mappings": [{"trigger": {"osc": {"_0": "/go"}}, "action": {"next": {}}}, {"trigger": {"osc": {"_0": "/x"}}}],
          "macroCollections": [{"name": "A", "items": ["\(UUID().uuidString)", "not a uuid"]}],
          "canvases": [{"name": "Wide"}]
        }
        """
        do {
            let s = try dec.decode(ShowConfig.self, from: Data(show.utf8))
            check("14.playlists.badOneSkipped", s.playlists.count == 2)
            check("14.playlistItems.badItemSkipped", s.playlists.first?.items.count == 2)
            check("14.playlist.defaultName", s.playlists.count > 1 && s.playlists[1].name == "Playlist" && s.playlists[1].items.isEmpty)
            check("14.rgba.alphaDefault", s.playlists.first?.items.last?.color?.a == 1)
            check("14.macro.unknownActionSkipped", s.macros.first?.actions.count == 2)
            check("14.macro.defaults", s.macros.count == 2 && s.macros[1].name == "Macro" && s.macros[0].color == .refresh)
            check("14.screen.unknownOutputIsNone", s.screens.first?.output == OutputTarget.none && s.screens.first?.width == 1920)
            check("14.screen.role", s.screens.count == 2 && s.screens[1].role == .stage)
            check("14.looks", s.looks.count == 2 && s.looks[1].name == "Look")
            check("14.timer.defaults", s.timers.first?.kind == .countdown && s.timers.first?.duration == 600 && s.timers.first?.allowsOverrun == true)
            check("14.message.defaults", s.messages.first?.box == MessageDef(name: "", template: "").box)
            check("14.mapping.missingActionSkipped", s.mappings.count == 1)
            check("14.collection.badIDSkipped", s.macroCollections.first?.items.count == 1)
        } catch {
            check("14.show.decodes", false)
        }
        let pres = """
        {"name": "Lenient", "groups": [
            {"id": "\(gid)", "name": "Chorus", "slides": [{"elements": [{"text": "hi"}]}, 7]},
            {"slides": "nope"},
            "garbage"
          ],
          "arrangements": [{"groupIDs": ["\(gid)", "bad"]}],
          "timeline": [{"slideID": "\(UUID().uuidString)", "time": 2.5}, {"time": 3}],
          "ccli": {"author": "Someone"},
          "otherTimings": {"x": {"cues": []}}
        }
        """
        do {
            let p = try dec.decode(Presentation.self, from: Data(pres.utf8))
            check("14.groups.badOneSkipped", p.groups.count == 2)
            check("14.group.colorDefault", p.groups.first?.color == SlideGroup.defaultColor(for: "Chorus"))
            check("14.slides.badOneSkipped", p.groups.first?.slides.count == 1)
            check("14.arrangement.lossyIDs", p.arrangements.first?.groupIDs.count == 1 && p.arrangements.first?.name == "Arrangement")
            check("14.timeline.occurrenceDefault", p.timeline.count == 1 && p.timeline.first?.occurrence == 0)
            check("14.ccli.partial", p.ccli.author == "Someone" && p.ccli.songNumber == "")
            check("14.storedTiming.fromMapDefault", p.otherTimings["x"]?.fromMap == false)
        } catch {
            check("14.presentation.decodes", false)
        }
        // Round trip: encoders unchanged, so what is written reads back the same.
        let m = MediaRef(path: "/tmp/a.mov", kind: .video, loop: false, muted: true)
        let back = (try? JSONEncoder().encode(m)).flatMap { try? JSONDecoder().decode(MediaRef.self, from: $0) }
        check("14.mediaRef.roundTrip", back == m)
        check("14.mediaRef.kindRequired", (try? JSONDecoder().decode(MediaRef.self, from: Data(#"{"path": "/x"}"#.utf8))) == nil)
        check("14.box.partial", (try? JSONDecoder().decode(Box.self, from: Data(#"{"x": 5}"#.utf8)))?.w == canvasSize.width)
        check("14.canvasPart.partial", (try? JSONDecoder().decode(CanvasPart.self, from: Data(#"{"w": 0.5}"#.utf8))) == CanvasPart(x: 0, y: 0, w: 0.5, h: 1))
        check("14.screenLook.lossyLayers", (try? JSONDecoder().decode(ScreenLook.self, from: Data(#"{"layers": ["slide", "holograms"]}"#.utf8)))?.layers == [.slide])
    }

    // Bug 18: saving a macro, message or timer again by name keeps its id.
    private static func replaceByName(_ check: (String, Bool) -> Void) {
        var list = [Macro(name: "A"), Macro(name: "B", actions: [.next])]
        let id = list[1].id
        AssistantTools.replaceByName(&list, Macro(name: "B", actions: [.previous]))
        check("18.macro.idKept", list.count == 2 && list[1].id == id && list[1].actions == [.previous])
        AssistantTools.replaceByName(&list, Macro(name: "C"))
        check("18.macro.newAppended", list.count == 3 && list[2].name == "C")
    }

    // Bugs 13 and 16: an unreadable show.json is never saved over; a failed save stays dirty and is reported.
    private static func storeFailures(_ check: (String, Bool) -> Void) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cs-bugfix-store-\(UUID().uuidString)")
        try? fm.createDirectory(at: root.appendingPathComponent("Presentations"), withIntermediateDirectories: true)
        let showFile = root.appendingPathComponent("show.json")
        let original = Data("{\"precious\": true}".utf8)
        try? original.write(to: showFile)
        try? fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: showFile.path)
        let s = Store(root: root)
        s.editShow { $0.playlists.append(Playlist(name: "Should not be saved")) }
        s.saveNow()
        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: showFile.path)
        check("13.unreadable.locked", s.showFileLocked)
        check("13.unreadable.notOverwritten", (try? Data(contentsOf: showFile)) == original)
        check("13.unreadable.noStarterLibrary", s.presentations.isEmpty)

        // A presentation that can't be written (the folder read only) stays dirty and saves once it can.
        let dir = root.appendingPathComponent("Presentations")
        try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        let p = Presentation(name: "Unsaved", groups: [SlideGroup(name: "V", color: .white, slides: [.text("x")])])
        let before = s.problems.count
        s.update(p)
        s.saveNow()
        let file = dir.appendingPathComponent("Unsaved.json")   // named as in the app
        check("16.failedSave.reported", s.problems.count > before && !fm.fileExists(atPath: file.path))
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        s.saveNow()
        check("16.failedSave.retried", fm.fileExists(atPath: file.path))
        try? fm.removeItem(at: root)
    }

    // Usage test: the connector keeps the operator's work on slides it did not change, connector
    // announcement loops step, a slide takes the screens from the announcements, Reopen Output Windows brings back
    // a closed window, and a stage box off the canvas is pulled back on.
    private static func usageTest1018(_ check: (String, Bool) -> Void) async {
        let store = Store.shared, live = Live.shared
        // update_presentation keeps spans, style and the element on an unchanged slide.
        var point1 = Slide.text("Roots grow in the dark")
        point1.elements[0].spans = [{ var t = TextSpan(text: "Roots"); t.bold = true; return t }(), TextSpan(text: " grow in the dark")]
        point1.elements[0].style = store.defaultTheme.text
        point1.notes = "kept notes"
        let elementID = point1.elements[0].id
        var point3 = Slide.text("Old words here")
        point3.elements[0].spans = [{ var t = TextSpan(text: "Old"); t.italic = true; return t }(), TextSpan(text: " words here")]
        let msg = Presentation(name: "Usage 1018 Message", kind: .message, groups: [
            SlideGroup(name: "Point 1", color: .white, slides: [point1]),
            SlideGroup(name: "Point 3", color: .white, slides: [point3])])
        store.update(msg)
        _ = await AssistantTools.run("update_presentation", ["presentation": msg.id.uuidString, "groups": [
            ["name": "Point 1", "slides": [["text": "Roots grow in the dark"]]],
            ["name": "Point 3", "slides": [["text": "Old words changed here"]]]]], confirm: { _ in true })
        let after = store.presentation(msg.id)
        let e1 = after?.groups.first?.slides.first?.elements.first
        check("15.update.unchanged.sameElement", e1?.id == elementID)
        check("15.update.unchanged.keepsSpans", e1?.spans?.first?.bold == true && e1?.spans?.first?.text == "Roots")
        check("15.update.unchanged.keepsStyle", e1?.style != nil)
        check("15.update.unchanged.keepsNotes", after?.groups.first?.slides.first?.notes == "kept notes")
        let e3 = after?.groups.last?.slides.first?.elements.first
        check("15.update.changed.newText", e3?.text == "Old words changed here")
        check("15.update.changed.spansFollow", e3?.spans?.first?.italic == true && e3?.spans?.first?.text == "Old"
              && e3?.spans.map { $0.map(\.text).joined() } == "Old words changed here")

        // create_presentation: an announcement loop with no times steps every 8 seconds.
        let made = await AssistantTools.run("create_presentation", ["name": "Usage 1018 Announcements", "kind": "announcement",
            "groups": [["name": "Cards", "slides": [["text": ""], ["text": ""], ["text": "", "auto_advance_seconds": 12.0]]]]],
            confirm: { _ in true })
        let ann = store.presentations.first { $0.name == "Usage 1018 Announcements" }
        let times = ann?.groups.first?.slides.map(\.autoAdvance) ?? []
        check("15.create.announcementLoops", ann?.loops == true && !made.isError)
        check("15.create.announcementTimed", times == [8, 8, 12])

        // A slide of another kind clears the announcements and the card it put on the media layer.
        if var a = ann {
            let card = MediaRef(path: "#203040", kind: .color)
            a.groups[0].slides[0].media = card
            store.update(a)
            live.perform(.clearAll, source: "test")
            live.perform(.triggerSlide(presentation: a.id, index: 0), source: "test")
            check("15.announcement.up", live.announcement != nil && live.media != nil)
            live.perform(.triggerSlide(presentation: a.id, index: 1), source: "test")
            check("15.announcement.nextKeepsLayer", live.announcement?.index == 1)
            live.perform(.triggerSlide(presentation: msg.id, index: 0), source: "test")
            check("15.slide.clearsAnnouncement", live.announcement == nil && live.slide?.presentationID == msg.id)
            check("15.slide.clearsAnnouncementCard", live.media == nil)
            live.perform(.clearAll, source: "test")
        } else {
            check("15.announcement.up", false)
        }

        // Reopen Output Windows brings back a window closed with its close button.
        if let i = store.show.screens.firstIndex(where: { $0.role == .audience }) {
            let sid = store.show.screens[i].id, name = store.show.screens[i].name, before = store.show.screens[i].output
            store.editShow { $0.screens[i].output = .window; $0.screens[i].enabled = true }
            live.showScreens = true
            OutputWindows.shared.sync()
            let w = NSApp.windows.first { $0.title == name && $0.frameAutosaveName == "Output-\(sid.uuidString)" }
            check("15.window.opened", w?.isVisible == true)
            w?.close()
            check("15.window.closed", w?.isVisible == false)
            OutputWindows.shared.sync(force: true)
            check("15.window.reopened", w?.isVisible == true)
            let c = w.map { $0.contentRect(forFrameRect: $0.frame) }
            check("15.window.screenShape", c.map { abs($0.width / $0.height - 16.0 / 9.0) < 0.02 } ?? false)
            store.editShow { $0.screens[i].output = before }
            OutputWindows.shared.sync()
        }

        // A stage box that runs off the canvas is pulled back on when the show loads.
        var show = store.show
        if !show.stageLayouts.isEmpty, !show.stageLayouts[0].items.isEmpty {
            show.stageLayouts[0].items[0].box = Box(x: 40, y: 40, w: 1920, h: 640)
            Defaults.repair(&show)
            let b = show.stageLayouts[0].items[0].box
            check("15.stage.boxOnCanvas", b.x + b.w <= 1920 && b.w == 1880)
        }
    }

    // Slides moved by hand. Songs move whole sections; everything else moves one slide.
    private static func slideMoves(_ check: (String, Bool) -> Void) {
        func names(_ p: Presentation, _ a: UUID? = nil) -> [String] { p.playOrder(a).map { $0.slide.label.isEmpty ? $0.group.name : $0.slide.label } }
        func words(_ p: Presentation, _ a: UUID? = nil) -> [String] { p.playOrder(a).map { $0.slide.elements.first?.text ?? "" } }
        let v = SlideGroup(name: "Verse", color: .white, slides: [slide("v1"), slide("v2")])
        let c = SlideGroup(name: "Chorus", color: .white, slides: [slide("c1"), slide("c2")])
        let b = SlideGroup(name: "Bridge", color: .white, slides: [slide("b1")])
        var song = Presentation(name: "Move Song", kind: .song, groups: [v, c, b])
        // Dragging v2 onto b1 (later): Verse lands after Bridge, both its slides together.
        check("209.song.later", song.moveSlides(from: 1, to: 4, arrangement: nil) && words(song) == ["c1", "c2", "b1", "v1", "v2"])
        // Dragging b1 onto c2 (earlier): Bridge lands before Chorus.
        check("209.song.earlier", song.moveSlides(from: 2, to: 1, arrangement: nil) && words(song) == ["b1", "c1", "c2", "v1", "v2"])
        check("209.song.sameSection", !song.moveSlides(from: 1, to: 2, arrangement: nil))
        // In an arrangement only that place moves; the groups as written stay put.
        let arr = Arrangement(name: "A", groupIDs: [v.id, c.id, v.id, c.id, b.id])
        song.arrangements = [arr]; song.arrangementID = arr.id
        let written = song.groups.map(\.id)
        check("209.song.arrangement", song.moveSlides(from: 8, to: 0, arrangement: arr.id)
              && words(song, arr.id) == ["b1", "v1", "v2", "c1", "c2", "v1", "v2", "c1", "c2"] && song.groups.map(\.id) == written)

        // A sermon in one group: a slide moves on its own.
        var sermon = Presentation(name: "Move Sermon", kind: .message, groups: [SlideGroup(name: "Sermon", color: .white, slides: (1...5).map { slide("s\($0)") })])
        check("209.message.later", sermon.moveSlides(from: 0, to: 3, arrangement: nil) && words(sermon) == ["s2", "s3", "s4", "s1", "s5"])
        check("209.message.earlier", sermon.moveSlides(from: 4, to: 0, arrangement: nil) && words(sermon) == ["s5", "s2", "s3", "s4", "s1"])
        // One-slide groups move whole and keep their names.
        var tmpl = Presentation(name: "Move Template", kind: .message, groups: ["Title", "Scripture", "Point 1"].map { SlideGroup(name: $0, color: .white, slides: [slide($0)]) })
        check("209.message.loneGroups", tmpl.moveSlides(from: 2, to: 0, arrangement: nil) && names(tmpl) == ["Point 1", "Title", "Scripture"] && tmpl.groups.count == 3)
        // A lone slide into a bigger group keeps its group's name as its label; the empty group goes.
        tmpl.groups[1].slides.append(slide("Title 2"))
        check("209.message.intoGroup", tmpl.moveSlides(from: 0, to: 2, arrangement: nil) && words(tmpl) == ["Title", "Title 2", "Point 1", "Scripture"]
              && names(tmpl)[2] == "Point 1" && tmpl.groups.count == 2)
        // Announcements move single slides too.
        var ann = Presentation(name: "Move Loop", kind: .announcement, groups: [SlideGroup(name: "Announcements", color: .white, slides: (1...3).map { slide("a\($0)") })])
        check("209.announcement", ann.moveSlides(from: 2, to: 0, arrangement: nil) && words(ann) == ["a3", "a1", "a2"])
    }


    // Presentation files are named as in the app, follow renames, number duplicates, and old id names are renamed.
    private static func namedFiles(_ check: (String, Bool) -> Void) {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cs-bugfix-names-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("Presentations")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data("{}".utf8).write(to: root.appendingPathComponent("show.json"))
        func files() -> Set<String> { Set(((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".json") }) }
        // An old library: a file named by id.
        let old = Presentation(name: "Way Maker", groups: [SlideGroup(name: "V", color: .white, slides: [.text("x")])])
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        try? enc.encode(old).write(to: dir.appendingPathComponent("\(old.id.uuidString).json"))
        let s = Store(root: root)
        check("212.migrated", files() == ["Way Maker.json"] && s.presentation(old.id) != nil)
        // Same name twice, and names Finder can't take.
        let twin = Presentation(name: "Way Maker", groups: [])
        let odd = Presentation(name: "AM/PM: Welcome", groups: [])
        s.update(twin); s.update(odd); s.saveNow()
        check("212.duplicateNumbered", files() == ["Way Maker.json", "Way Maker 2.json", "AM-PM- Welcome.json"])
        // A rename moves the file; a change of capitals only keeps one file.
        var r = s.presentation(old.id)!; r.name = "Way Maker (Live)"; s.update(r); s.saveNow()
        check("212.renamed", files() == ["Way Maker (Live).json", "Way Maker 2.json", "AM-PM- Welcome.json"])
        r.name = "way maker (live)"; s.update(r); s.saveNow()
        check("212.caseOnly", files().count == 3 && files().contains("way maker (live).json"))
        // Reopened: same names, nothing renamed, everything there.
        let again = Store(root: root)
        check("212.stable", files().count == 3 && again.presentations.count == 3 && again.presentation(twin.id) != nil)
        try? fm.removeItem(at: root)
    }


    // Data-only backups that restore (and undo), and missing media found, relinked and moved.
    private static func backupsAndMedia(_ check: (String, Bool) -> Void) {
        let store = Store.shared, fm = FileManager.default
        let keep = Presentation(name: "Backup Keeper", groups: [SlideGroup(name: "V", color: .white, slides: [.text("k")])])
        store.update(keep)
        guard let dest = Backups.shared.backUp(note: "test") else { check("213.backup.made", false); return }
        check("213.backup.made", fm.fileExists(atPath: dest.appendingPathComponent("show.json").path)
              && fm.fileExists(atPath: dest.appendingPathComponent("Presentations/Backup Keeper.json").path))
        check("213.backup.noMedia", !fm.fileExists(atPath: dest.appendingPathComponent("Media").path))
        // Something added after the backup goes when it is restored, and comes back with undo.
        let later = Presentation(name: "Made After Backup", groups: [SlideGroup(name: "V", color: .white, slides: [.text("x")])])
        store.update(later)
        if let e = Backups.shared.entries.first(where: { $0.folder.lastPathComponent == dest.lastPathComponent }) {
            try? Backups.shared.restore(e)
        }
        check("213.restore", store.presentation(later.id) == nil && store.presentation(keep.id) != nil)
        store.undo()
        check("213.restore.undo", store.presentation(later.id) != nil)
        check("213.backups.kept", fm.fileExists(atPath: dest.appendingPathComponent("show.json").path) && Backups.shared.entries.count >= 2)

        // Missing media: a slide's file deleted, found missing, relinked; a file moved in from a temporary place.
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cs-media-\(UUID().uuidString)")
        let other = tmp.appendingPathComponent("Media Folder")
        try? fm.createDirectory(at: other, withIntermediateDirectories: true)
        let a = tmp.appendingPathComponent("bg.png"), b = other.appendingPathComponent("bg found.png")
        try? Data([1]).write(to: a); try? Data([2]).write(to: b)
        var slide = Slide.text("m"); slide.media = MediaRef(path: a.path, kind: .image)
        let p = Presentation(name: "Media Check", groups: [SlideGroup(name: "V", color: .white, slides: [slide])])
        store.update(p)
        try? fm.removeItem(at: a)
        let miss = MediaCheck.missing()
        check("213.missing.found", miss.contains { $0.path == a.path && $0.usedBy.contains("Media Check") })
        MediaCheck.relink(a.path, to: b.path)
        check("213.relinked", store.presentation(p.id)?.groups.first?.slides.first?.media?.path == b.path
              && !MediaCheck.missing().contains { $0.path == a.path })
        let moved = try? MediaCheck.move(b.path, into: tmp)
        check("213.moved", moved.map { fm.fileExists(atPath: $0) && store.presentation(p.id)?.groups.first?.slides.first?.media?.path == $0 } ?? false
              && !fm.fileExists(atPath: b.path))
        try? fm.removeItem(at: tmp)
    }


    // Moving a library copies its own files; a move lands in the folder or a CueScreens folder in it;
    // the lock tells another Mac (recent) from a stale one or a copy here that has quit.
    private static func libraryLocation(_ check: (String, Bool) -> Void) {
        let fm = FileManager.default
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("cs-libloc-\(UUID().uuidString)")
        let src = tmp.appendingPathComponent("src"), empty = tmp.appendingPathComponent("empty"), busy = tmp.appendingPathComponent("busy")
        for d in [src.appendingPathComponent("Presentations"), src.appendingPathComponent("Media"), empty, busy] { try? fm.createDirectory(at: d, withIntermediateDirectories: true) }
        try? Data("{}".utf8).write(to: src.appendingPathComponent("show.json"))
        try? Data("{}".utf8).write(to: src.appendingPathComponent("Presentations/Song.json"))
        try? Data([1]).write(to: busy.appendingPathComponent("other file.txt"))
        check("214.isLibrary", LibraryLocation.isLibrary(src) && !LibraryLocation.isLibrary(empty))
        check("214.target.empty", LibraryLocation.moveTarget(in: empty) == empty)
        check("214.target.busy", LibraryLocation.moveTarget(in: busy) == busy.appendingPathComponent(LibraryLocation.folderName))
        let dest = LibraryLocation.moveTarget(in: busy)
        try? LibraryLocation.copyLibrary(from: src, to: dest)
        check("214.copied", LibraryLocation.isLibrary(dest) && fm.fileExists(atPath: dest.appendingPathComponent("Presentations/Song.json").path)
              && fm.fileExists(atPath: src.appendingPathComponent("show.json").path))
        func hold(_ host: String, _ pid: Int32, _ ago: Double) {
            let o: [String: Any] = ["host": host, "pid": Int(pid), "at": Date().timeIntervalSince1970 - ago]
            try? JSONSerialization.data(withJSONObject: o).write(to: src.appendingPathComponent(LibraryLock.name))
        }
        hold("Another Mac", 123, 30)
        check("214.lock.otherMac", LibraryLock.otherHolder(src)?.host == "Another Mac")
        hold("Another Mac", 123, 600)
        check("214.lock.stale", LibraryLock.otherHolder(src) == nil)
        hold(LibraryLock.host, 999_999, 5)
        check("214.lock.quitHere", LibraryLock.otherHolder(src) == nil)
        hold(LibraryLock.host, getpid(), 5)
        check("214.lock.mine", LibraryLock.otherHolder(src) == nil)
        try? fm.removeItem(at: tmp)
    }


    // A screen set to words only for songs leaves out the media layer while a song is live, not otherwise.
    private static func songsWordsOnly(_ check: (String, Bool) -> Void) {
        let store = Store.shared, live = Live.shared
        guard let screen = store.show.screens.first, let li = store.show.looks.firstIndex(where: { $0.id == store.currentLook.id }) else {
            check("218.setup", false); return
        }
        let before = store.show.looks[li]
        store.editShow { $0.looks[li].screens[screen.id] = ScreenLook(layers: [.media, .slide], songsWordsOnly: true) }
        let song = Presentation(name: "Key Song", kind: .song, groups: [SlideGroup(name: "V", color: .white, slides: [.text("la")])])
        let other = Presentation(name: "Key Graphic", kind: .other, groups: [SlideGroup(name: "G", color: .white, slides: [.text("")])])
        store.update(song); store.update(other)
        live.perform(.triggerSlide(presentation: other.id, index: 0), source: "test")
        check("218.other.media", store.liveLook(for: screen.id).layers.contains(.media))
        live.perform(.triggerSlide(presentation: song.id, index: 0), source: "test")
        let l = store.liveLook(for: screen.id)
        check("218.song.wordsOnly", !l.layers.contains(.media) && l.layers.contains(.slide))
        store.editShow { $0.looks[li].screens[screen.id] = ScreenLook(layers: [.media, .slide]) }
        check("218.off.media", store.liveLook(for: screen.id).layers.contains(.media))
        live.perform(.clear(.slide), source: "test")
        store.editShow { $0.looks[li] = before }
    }


    // A canvas video with no frame yet holds its change back (no dissolve over black), for at most 2.5 s.
    private static func canvasHold(_ check: (String, Bool) -> Void) {
        var t = FrameCompositor.LayerTrack()
        let canvas = MediaCanvas(name: "Test LED")
        let red = CIImage(color: CIColor(red: 1, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: 16, height: 16))
        t.set(key: "old", picture: .still(red), transition: .cut, now: 0)
        t.set(key: "new", picture: .canvas(.loop("/nonexistent/never-ready-\(UUID().uuidString).mp4"), canvas, CanvasPart()),
              transition: Transition(kind: .dissolve, duration: 1), now: 10)
        t.holdUntilReady(10.6)
        check("219.held", t.entries.count == 2 && t.entries[1].start == 10.6 && t.progress(t.entries[1], 10.6) == 0)
        t.holdUntilReady(13)
        check("219.gaveUp", t.entries[1].start == 10.6)
        var s = FrameCompositor.LayerTrack()
        s.set(key: "a", picture: .still(red), transition: .cut, now: 0)
        s.set(key: "b", picture: .still(red), transition: Transition(kind: .dissolve, duration: 1), now: 10)
        s.holdUntilReady(10.5)
        check("219.stillNotHeld", s.entries[1].start == 10)
    }


    // The vocal follower's rules, with heard words and no audio.
    // Soft loops. Off, a file plays as it is; a made copy is FADE shorter, the source's size, and its last
    // frame leads into its first (Beach Waves 3, 1080p, where this Mac has it).
    private static func softLoops(_ check: (String, Bool) -> Void) async {
        // A clip named through a linked folder is the same clip.
        do {
            let fm = FileManager.default, base = fm.temporaryDirectory.appendingPathComponent("softloop-link-\(UUID().uuidString.prefix(6))")
            let real = base.appendingPathComponent("Real"), link = base.appendingPathComponent("Link")
            try? fm.createDirectory(at: real, withIntermediateDirectories: true)
            fm.createFile(atPath: real.appendingPathComponent("clip.mov").path, contents: Data([0]))
            try? fm.createSymbolicLink(at: link, withDestinationURL: real)
            check("237.linkedFolder", SoftLoop.canonical(link.appendingPathComponent("clip.mov").path) == SoftLoop.canonical(real.appendingPathComponent("clip.mov").path))
            try? fm.removeItem(at: base)
        }
        // A looping background clip to test with: CUESCREENS_SOFTLOOP_CLIP=<path to a .mov or .mp4>; skipped without one.
        let src = NSString(string: ProcessInfo.processInfo.environment["CUESCREENS_SOFTLOOP_CLIP"] ?? "~/Movies/softloop-test.mov").expandingTildeInPath
        check("232.offPlaysOriginal", SoftLoop.shared.playablePath(src) == src)
        guard FileManager.default.fileExists(atPath: src) else { check("232.skippedNoClip", true); return }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("softloop-test-\(UUID().uuidString).mp4")
        let ok = await SoftLoop.makeSoftLoop(src: URL(fileURLWithPath: src), out: out, fade: SoftLoop.fade)
        check("232.made", ok)
        guard ok else { return }
        let a = AVURLAsset(url: URL(fileURLWithPath: src)), b = AVURLAsset(url: out)
        let da = (try? await a.load(.duration).seconds) ?? 0, db = (try? await b.load(.duration).seconds) ?? 0
        check("232.fadeShorter", abs((da - db) - SoftLoop.fade) < 0.15)
        let sa = try? await a.loadTracks(withMediaType: .video).first?.load(.naturalSize)
        let sb = try? await b.loadTracks(withMediaType: .video).first?.load(.naturalSize)
        check("232.sameSize", sa != nil && sa == sb)
        // The seam: the copy's last frame against its first, and against a frame 2 s before the end.
        let gen = AVAssetImageGenerator(asset: b); gen.requestedTimeToleranceBefore = .zero; gen.requestedTimeToleranceAfter = .zero
        func frame(_ t: Double) async -> [UInt8]? {
            guard let (img, _) = try? await gen.image(at: CMTime(seconds: t, preferredTimescale: 600)) else { return nil }
            let w = 64, h = 36
            guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            guard let d = ctx.data else { return nil }
            return Array(UnsafeBufferPointer(start: d.assumingMemoryBound(to: UInt8.self), count: w * h * 4))
        }
        func diff(_ x: [UInt8]?, _ y: [UInt8]?) -> Double {
            guard let x, let y, x.count == y.count else { return 999 }
            return Double(zip(x, y).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(x.count)
        }
        let first = await frame(0), last = await frame(db - 0.06), earlier = await frame(db - SoftLoop.fade - 0.06)
        check("232.seamless", diff(last, first) < diff(earlier, first) && diff(last, first) < 6)
        try? FileManager.default.removeItem(at: out)
    }

    // The playheads' times, and nothing shown when nothing timed is on the outputs.
    private static func playheads(_ check: (String, Bool) -> Void) {
        check("233.clock", PlayheadStrip.clock(0) == "0:00" && PlayheadStrip.clock(65.9) == "1:05" && PlayheadStrip.clock(3725) == "1:02:05")
        Live.shared.perform(.clearAll, source: "test")
        check("233.nothingTimed", PlayheadStrip.heads(live: Live.shared, deck: AudioDeck.shared, store: Store.shared).filter { $0.id != "music" }.isEmpty)
    }

    // A still screen isn't rendered or sent again for a sink that only needs a still now and then; others get every
    // frame. CueLights isn't shared to when it isn't open.
    private final class CountingSink: FrameSink, @unchecked Sendable {
        let every: Double?; private let lock = NSLock(); private var n = 0
        init(every: Double?) { self.every = every }
        var repeatStillEvery: Double? { every }
        var count: Int { lock.lock(); defer { lock.unlock() }; return n }
        func deliver(_ buffer: CVPixelBuffer) { lock.lock(); n += 1; lock.unlock() }
    }
    @MainActor private static func stillFrames(_ check: (String, Bool) -> Void) async {
        Live.shared.perform(.clearAll, source: "test")
        check("236.pictures", FrameCompositor.isStill(.still(CIImage.empty())) && FrameCompositor.isStill(.overlay(CIImage.empty(), videos: []))
              && !FrameCompositor.isStill(.camera) && !FrameCompositor.isStill(.ndi))
        let id = UUID()
        let a = FrameCompositor(screenID: id, width: 320, height: 180, frameRate: 30, keying: false)
        let b = FrameCompositor(screenID: id, width: 320, height: 180, frameRate: 30, keying: false)
        let still = CountingSink(every: 1), every = CountingSink(every: nil)
        a.add(still); b.add(every); a.start(); b.start()
        try? await Task.sleep(nanoseconds: 1_600_000_000)
        a.stop(); b.stop()
        check("236.stillSkipped", still.count >= 1 && still.count <= 4)
        check("236.everyFrame", every.count >= 30)
        check("236.noCueLightsNoShare", LightsShareOutputs.cueLightsRunning || LightsShareOutputs.shared.running.isEmpty)
    }

    // Renaming a presentation by its name (double-click in the library or the slide grid's title).
    /// Who set up a slide's cues and a macro's steps, the Changes list, and taking back one older change.
    private static func editModeChanges(_ check: (String, Bool) -> Void) {
        let store = Store.shared
        let p = Presentation(name: "Edit Mode Test", kind: .song, groups: [SlideGroup(name: "V", color: .white, slides: [.text("one"), .text("two")])])
        Store.withTestActing { store.update(p) }
        let sid = p.groups[0].slides[0].id
        // Claude adds a cue through the connector.
        let before = store.snapshot()
        Store.connectorActing = true
        store.editSlide(sid, in: p.id) { $0.actions = [.clearAll] }
        Store.connectorActing = false
        store.registerConnectorUndo(before, name: "Claude: a cue on Edit Mode Test")
        let cue = store.presentation(p.id)?.groups[0].slides[0]
        check("239.aiStamped", cue?.cuesBy == "ai" && cue?.actions == [.clearAll])
        let aiEntry = store.changes.last
        check("239.aiLogged", aiEntry?.who == .ai && aiEntry?.name == "Claude: a cue on Edit Mode Test")
        // Then someone at the Mac adds a macro.
        let m = Macro(name: "Edit Mode Test Macro", actions: [.stopAudio])
        Store.withTestActing { store.editShow { $0.macros.append(m) } }
        check("239.youStamped", store.show.macros.first { $0.id == m.id }?.stepsBy == "you")
        check("239.youLogged", store.changes.last?.who == .you && store.changes.last?.name == "Added the Edit Mode Test Macro macro")
        // Taking back Claude's older change leaves the newer macro alone.
        if let e = aiEntry {
            check("239.noLaterOverlap", store.laterChanges(over: e).isEmpty)
            store.revert(e)
            check("239.revertedOne", store.presentation(p.id)?.groups[0].slides[0].actions.isEmpty == true)
            check("239.keptLater", store.show.macros.contains { $0.id == m.id })
            check("239.markedUndone", store.changes.first { $0.id == e.id }?.undone == true && store.changes.last?.name.hasPrefix("Took back") == true)
        }
        if let look = store.show.looks.first {
            check("239.sentence", Action.setLook(look.id).sentence == "Every screen to the \(look.name) look" && Action.setLook(look.id).stepTag == "Look")
        }
        store.editShow { $0.macros.removeAll { $0.id == m.id } }
        store.delete(p.id)
    }

    private static func renameInPlace(_ check: (String, Bool) -> Void) {
        let store = Store.shared
        let p = Presentation(name: "Rename Me", kind: .song, groups: [SlideGroup(name: "V", color: .white, slides: [.text("x")])])
        store.update(p); store.saveNow()
        let dir = store.root.appendingPathComponent("Presentations")
        func has(_ f: String) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent(f).path) }
        check("231.renamed", RenamableName.rename(p.id, to: "  Renamed Song  ") && store.presentation(p.id)?.name == "Renamed Song")
        store.saveNow()
        check("231.fileFollows", has("Renamed Song.json") && !has("Rename Me.json"))
        check("231.emptyKeeps", !RenamableName.rename(p.id, to: "   ") && store.presentation(p.id)?.name == "Renamed Song")
        check("231.sameIsNoChange", !RenamableName.rename(p.id, to: "Renamed Song"))
    }

    /// Security: what Claude sets up never sends off this Mac without the operator's yes, and the
    /// network rules for other computers.
    private static func securityGuards(_ check: (String, Bool) -> Void) async {
        let store = Store.shared
        let macro: [String: Any] = ["name": "Guard Test", "actions": [["http": ["method": "POST", "url": "https://guard-test.invalid/x", "body": "hi"]]]]
        var asked = ""
        let no = await AssistantTools.run("set_object", ["kind": "macro", "object": macro]) { q in asked = q; return false }
        check("sec.outboundAsked", asked.contains("guard-test.invalid"))
        check("sec.outboundRefusedUndone", no.isError && !store.show.macros.contains { $0.name == "Guard Test" })
        let yes = await AssistantTools.run("set_object", ["kind": "macro", "object": macro]) { _ in true }
        check("sec.outboundAllowedKept", !yes.isError && store.show.macros.contains { $0.name == "Guard Test" })
        var askedAgain = false
        _ = await AssistantTools.run("set_object", ["kind": "macro", "id": "Guard Test", "object": ["name": "Guard Test"]]) { _ in askedAgain = true; return true }
        check("sec.knownDestinationNotAskedAgain", !askedAgain)
        _ = await AssistantTools.run("delete_object", ["kind": "macro", "id": "Guard Test"]) { _ in true }
        var streamAsked = false
        let stream = await AssistantTools.run("broadcast", ["action": "status", "server": "rtmp://guard-test.invalid/live"]) { _ in streamAsked = true; return false }
        check("sec.streamServerAsked", streamAsked && Broadcast.shared.customServer != "rtmp://guard-test.invalid/live" && !stream.isError)
        check("sec.streamAddressRules", Broadcast.isStreamAddress("rtmp://a.example/live") && !Broadcast.isStreamAddress("file:/tmp/x")
              && !Broadcast.isStreamAddress("rtmp://a.example/live|file:/tmp/x") && !Broadcast.isStreamAddress("rtmp://a.example/[f=flv]x"))
        var readAsked = false
        _ = await AssistantTools.run("read_document", ["path": "~/.ssh/notes.txt"]) { _ in readAsked = true; return false }
        check("sec.hiddenFileAsked", readAsked)
        check("sec.documentsFree", DocumentText.isUsualPlace("~/Documents/Sermon.docx") && !DocumentText.isUsualPlace("~/Library/Keychains/x.txt"))
        let keep = store.show.control
        store.editShow { $0.control.allowRemoteControl = false; $0.control.allowedHosts = [] }
        // The real call (a setting named control), with a harmless port change alongside, so the check proves the
        // call reached the control settings and only the network keys were held back.
        let aiTry = await AssistantTools.run("set_object", ["kind": "setting", "id": "control", "object": ["value": [
            "allowRemoteControl": true, "allowedHosts": ["1.2.3.4"], "tcpPort": 57999]]]) { _ in true }
        check("sec.aiControlCallApplied", !aiTry.isError && store.show.control.tcpPort == 57999)
        check("sec.aiCantOpenNetwork", !store.show.control.allowRemoteControl && store.show.control.allowedHosts.isEmpty)
        NetAccess.update(store.show.control)
        check("sec.loopbackAlways", NetAccess.allows(host: "127.0.0.1") && NetAccess.allows(host: "::1"))
        check("sec.remoteOffRefused", !NetAccess.allows(host: "192.168.1.20"))
        var on = store.show.control; on.allowRemoteControl = true; on.allowedHosts = ["192.168.1.20"]
        NetAccess.update(on)
        check("sec.allowListed", NetAccess.allows(host: "::ffff:192.168.1.20") && !NetAccess.allows(host: "192.168.1.21"))
        check("sec.networkNoWindow", !TextCommand.run("window Finder", source: "TCP") && !TextCommand.run("camera", source: "HTTP"))
        // UDP sync can't act on the screens; its sender's address can be faked.
        let beforeUDP = Live.shared.stageMessage
        let udpCommand = try! JSONSerialization.data(withJSONObject: ["type": "command", "text": "stage UDP test"])
        PlaybackSync.shared.receive(udpCommand, from: nil, overUDP: true)
        check("sec.udpNoCommand", Live.shared.stageMessage == beforeUDP)
        PlaybackSync.shared.receive(udpCommand, from: nil)          // the same message from this app itself does act
        check("sec.syncCommandStillWorks", Live.shared.stageMessage == "UDP test")
        Live.shared.perform(.hideStageMessage, source: "Test")
        check("sec.udpConnectionOnly", PlaybackSync.connectionOnly == ["cue", "command"])
        // The web remote: five wrong passwords from one address lock that address out, and nobody else.
        PasswordGuard.reset()
        for _ in 0..<PasswordGuard.limit { PasswordGuard.failed("192.168.1.30") }
        check("sec.guessLockout", PasswordGuard.isLockedOut("::ffff:192.168.1.30") && !PasswordGuard.isLockedOut("192.168.1.31"))
        check("sec.guessLockoutEnds", !PasswordGuard.isLockedOut("192.168.1.30", now: Date().addingTimeInterval(PasswordGuard.lockout + 1)))
        PasswordGuard.reset()
        for _ in 0..<(PasswordGuard.limit - 1) { PasswordGuard.failed("192.168.1.32") }
        PasswordGuard.succeeded("192.168.1.32"); PasswordGuard.failed("192.168.1.32")
        check("sec.guessResetOnSuccess", !PasswordGuard.isLockedOut("192.168.1.32"))
        PasswordGuard.reset()
        check("sec.remoteNoLocalStorage", !RemotePage.html.contains("localStorage.setItem"))
        check("names.ndiPrefix", NDIOutputs.prefix == "Churchfront Screens ")
        await releaseReviewGuards(check)
        store.editShow { $0.control = keep }
        NetAccess.update(store.show.control)
    }

    /// The pre-release review's findings: every way around a guard gets the same answer as the direct way.
    private static func releaseReviewGuards(_ check: (String, Bool) -> Void) async {
        let store = Store.shared
        store.editShow { $0.control.allowRemoteControl = false; $0.control.allowedHosts = [] }
        NetAccess.update(store.show.control)

        // Sync: a Bonjour service name proves nothing about who answers, so it is never trusted by name.
        let service = NWConnection(to: .service(name: "Guard Test", type: "_cfplayback._tcp", domain: "local.", interface: nil), using: .tcp)
        check("sec.serviceNameNotTrusted", !NetAccess.allows(service))
        // This Mac's own network address counts as this Mac (Bonjour resolves an app here to it); others don't.
        let mine = NetAccess.localAddresses().first { !NetAccess.isLoopback($0) && !$0.hasPrefix("fe80") }
        check("sec.thisMacAddressLocal", mine.map { NetAccess.isThisMac($0) && NetAccess.allows(host: $0) } ?? true)
        check("sec.otherAddressRefused", !NetAccess.isThisMac("203.0.113.5") && !NetAccess.allows(host: "203.0.113.5"))

        // Network commands: a window or camera is refused however the command is worded.
        let win = WindowFeed.ref(bundleID: "", app: "guard-test-app", title: "")
        store.editShow { $0.media.append(win) }
        let wrapped = "go to media \(win.id.uuidString)"
        let parsed = CommandParser.parse(wrapped)
        check("sec.wrapperParsesToWindow", parsed.contains(where: TextCommand.capturesThisMac))
        check("sec.wrapperRefusedFromNetwork", !TextCommand.run(wrapped, source: "TCP") && !TextCommand.run("media\t\(win.id.uuidString)", source: "OSC"))
        check("sec.otherCommandsStillWork", !CommandParser.parse("go to slide 1").contains(where: TextCommand.capturesThisMac))
        store.editShow { $0.media.removeAll { $0.id == win.id } }

        // Files: importing (or attaching a chart) from a hidden folder asks first, like reading does.
        let hidden = FileManager.default.temporaryDirectory.appendingPathComponent(".guard-test-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
        let note = hidden.appendingPathComponent("Guard Test Notes.txt")
        try? "Line one of a harmless test file".write(to: note, atomically: true, encoding: .utf8)
        let count = store.presentations.count
        var importAsked = false
        let imp = await AssistantTools.run("import_library", ["path": note.path]) { _ in importAsked = true; return false }
        check("sec.importAsksOutsideUsualPlaces", importAsked && imp.isError && store.presentations.count == count)
        var chartAsked = false
        _ = await AssistantTools.run("attach_chord_chart", ["presentation": "anything", "path": note.path]) { _ in chartAsked = true; return false }
        check("sec.chartAsksOutsideUsualPlaces", chartAsked)
        try? FileManager.default.removeItem(at: hidden)

        // Outbound: RossTalk is a destination like the rest, and a refused one leaves nothing behind.
        check("sec.rossTalkIsDestination", Action.sendRossTalk(host: "10.0.0.9", port: 7788, command: "GPI 1").destination == "RossTalk 10.0.0.9:7788")
        let ross: [String: Any] = ["name": "Ross Guard Test", "actions": [["sendRossTalk": ["host": "guard-test.invalid", "port": 7788, "command": "GPI 1"]]]]
        var rossAsked = ""
        let rossNo = await AssistantTools.run("set_object", ["kind": "macro", "object": ross]) { q in rossAsked = q; return false }
        check("sec.rossTalkAsked", rossAsked.contains("RossTalk guard-test.invalid:7788"))
        check("sec.rossTalkRefusedUndone", rossNo.isError && !store.show.macros.contains { $0.name == "Ross Guard Test" })

        // The Director address is the operator's to set, or Claude's with a yes.
        let dir = store.show.control.directorAddress
        _ = await AssistantTools.run("set_object", ["kind": "setting", "id": "control", "object": ["value": ["directorAddress": "198.51.100.7"]]]) { _ in true }
        check("sec.directorAddressOperatorOnly", store.show.control.directorAddress == dir)
        var dirAsked = false
        let dirNo = await AssistantTools.run("playback", ["action": "follow", "on": true, "director_address": "198.51.100.7"]) { _ in dirAsked = true; return false }
        check("sec.directorAddressAsked", dirAsked && dirNo.isError && store.show.control.directorAddress == dir)

        // Release tidy-up: no company folder baked in.
        check("names.noCompanyChartFolder", !(ChordCharts.defaultFolder?.path.contains("Dropbox-Churchfront") ?? false))
    }

    private static func vocalFollower(_ check: (String, Bool) -> Void) {
        let n = VocalFollower.normalise
        let song: [[String]] = [[],                                                          // 0 intro
            n("Spirit is my calm reflection\nThe Lamp on which I stand"),                    // 1 (10 words)
            n("When everything around me is moving\nI've never been more sure"),            // 2 (11 words)
            n("She can't She can't"),                                                           // 3 (4 words), then a blank
            [],                                                                               // 4 interlude
            n("Snow came and heat blew")]                                                     // 5
        func feed(_ f: inout VocalFollower, _ text: String, from t: Double = 0) -> [VocalFollower.Move] {
            n(text).enumerated().map { f.heard($0.element, at: t + Double($0.offset) * 0.4) }
        }
        // Out of the intro on the first sung words, then the flip at the second to last word, not before.
        var f = VocalFollower(slides: song, index: 0)
        let a = feed(&f, "spirit is")
        check("222.fromBlank", a.last == .go(1) && f.locked)
        let b = feed(&f, "my calm reflection the lamp on which", from: 1)
        check("222.notEarly", !b.contains { $0 != .none } && f.index == 1)
        check("222.flipSecondToLast", f.heard("i", at: 5) == .go(2))
        // Third to last as the setting.
        var g = VocalFollower(slides: song, index: 2, flipWords: 3)
        let c = feed(&g, "when everything around me is moving ive never been")
        check("222.flipThirdToLast", c.last == .go(3) && c.dropLast().allSatisfy { $0 == .none })
        // Before a blank: no flip on words; the blank after the singing stops (quiet 1.5 s), not while singing.
        var h = VocalFollower(slides: song, index: 3)
        let d = feed(&h, "she cant she cant", from: 10)
        check("222.holdBeforeBlank", d.allSatisfy { $0 == .none } && h.index == 3)
        check("222.holdWhileLoud", h.tick(now: 12.5, quiet: false) == .none)
        check("222.holdShortQuiet", h.tick(now: 12.2, quiet: true) == .none)
        check("222.blankAfterQuiet", h.tick(now: 13.0, quiet: true) == .go(4))
        var h2 = VocalFollower(slides: song, index: 3)
        _ = feed(&h2, "she cant she cant", from: 10)
        check("222.blankAfterLongHold", h2.tick(now: 17.5, quiet: false) == .go(4))
        // Out of the interlude on the next line's first words.
        let e = feed(&h, "snow came", from: 20)
        check("222.outOfInterlude", e.last == .go(5))
        // The singer is a slide ahead: re-lock forward; never back.
        var r = VocalFollower(slides: song, index: 1)
        _ = feed(&r, "spirit is my")
        let fwd = feed(&r, "when everything around", from: 2)
        check("222.relockForward", fwd.contains(.go(2)) && r.index == 2)
        let back = feed(&r, "spirit is my calm", from: 4)
        check("222.neverBack", back.allSatisfy { $0 == .none } && r.index == 2)
        // A recogniser's near miss still counts; a different word doesn't.
        check("222.nearMiss", VocalFollower.same("reflections", "reflection") && VocalFollower.same("everythin", "everything") && !VocalFollower.same("lamp", "ramp"))
        // Words missed in a line, then the next line heard half right ("we through inspiration").
        let ff: [[String]] = [n("That I put my hope in morning\nWhen it's always been my guide"),
                              n("We're grateful through inspiration\nSo why would we stop now"), n("We won't we won't")]
        var s = VocalFollower(slides: ff, index: 0)
        _ = feed(&s, "that i put my hope in morning")
        let skip = feed(&s, "my guide", from: 4)
        let on = feed(&s, "we through inspiration", from: 6)
        check("222.missedWordsStillFlip", skip.contains(.go(1)) || on.contains(.go(1)))
        check("222.relockLongWords", s.index >= 1)
        var s2 = VocalFollower(slides: ff, index: 0)
        _ = feed(&s2, "that i put my hope")
        check("222.distinctiveSkip", s2.heard("always", at: 3) == .none && s2.progress == 10)
        // Locked with the pace known, it flips by where the singer must be, without hearing the flip word.
        // Slide 1 has 11 words (flip at the 10th), sung at 0.6 s a word; at most two words guessed.
        var pr = VocalFollower(slides: song, index: 1); pr.pace = 0.6
        _ = n("spirit is my").enumerated().map { pr.heard($0.element, at: Double($0.offset) * 0.6) }
        check("228.capped", pr.tick(now: 2.0, quiet: false) == .none && pr.index == 1)
        _ = n("calm reflection the lamp on").enumerated().map { pr.heard($0.element, at: 1.8 + Double($0.offset) * 0.6) }
        check("228.predictedEarly", pr.tick(now: 4.5, quiet: false) == .none)
        check("228.predictedFlip", pr.tick(now: 5.4, quiet: false) == .go(2))
        check("228.newSlideWaits", pr.tick(now: 9.0, quiet: false) == .none && pr.index == 2)
        // A pause (nothing placed for longer than four words take): it waits for words.
        var pp = VocalFollower(slides: song, index: 1); pp.pace = 0.6
        _ = n("spirit is my calm reflection").enumerated().map { pp.heard($0.element, at: Double($0.offset) * 0.6) }
        check("228.pauseWaits", pp.tick(now: 2.4 + 3.2, quiet: true) == .none)
        // The last words are placed together. A guess sent again, or revised, doesn't move it twice; one
        // word that is in a slide further on doesn't jump there (slide 7 to 13 on "she").
        var g2 = VocalFollower(slides: song, index: 1)
        _ = g2.place(n("spirit is my"), at: 0)
        _ = g2.place(n("spirit is my"), at: 0.5)
        _ = g2.place(n("spirit is"), at: 0.6)
        check("229.revisionNoDouble", g2.progress == 3 && g2.index == 1)
        _ = g2.place(n("spirit is my calm"), at: 1.2)
        check("229.nextWord", g2.progress == 4)
        check("229.oneWordNoJump", g2.place(n("spirit is my calm she"), at: 1.8) == .none && g2.index == 1)
        // The refrain of Calm Reflection as a recogniser heard it (slides 11 to 17), placed as the app does, the
        // last eight words each time. Late settled words ("should she stop now") don't move it on; "can" is "can't";
        // a cut-off "f" is dropped; it never goes back and never races through the short slides.
        check("230.contraction", VocalFollower.same("can", "cant") && !VocalFollower.same("lamp", "ramp") && n("she can t f") == ["she", "can", "t"].filter { $0.count > 1 })
        let ffr: [[String]] = ["Since I placed my hope in Jesus\nShe's always been my guide", "She's thankful in every season\nSo why would She stop now",
            "She can't She can't\nShe can't stop", "She can't stop", "She can't She can't\nShe can't stop", "She can't stop",
            "Spirit is my calm reflection\nThe Lamp on which I stand"].map(n)
        func sing(_ f: inout VocalFollower, _ hist: inout [String], _ text: String, _ t: inout Double) -> [Int] {
            var moves: [Int] = []
            for w in n(text) {
                hist.append(w); t += 0.45
                if case .go(let j) = f.place(Array(hist.suffix(8)), at: t) { moves.append(j) }
                if case .go(let j) = f.tick(now: t, quiet: false) { moves.append(j) }
            }
            return moves
        }
        var rf = VocalFollower(slides: ffr, index: 1); rf.pace = 0.36
        var hist: [String] = [], tt = 0.0
        _ = sing(&rf, &hist, "shes thankful in every season so why would she", &tt)
        let late = sing(&rf, &hist, "should she stop now", &tt)
        check("230.lateWordsStay", late.count <= 1 && rf.index <= 2)
        let rest = sing(&rf, &hist, "she can she can she can f she can f she can she can she can stop she can stop spirit is my", &tt)
        check("230.inOrder", rest == rest.sorted() && Set(rest).count == rest.count && rf.index == 6)
        var cf = VocalFollower(slides: ffr, index: 1); cf.pace = 0.36
        var ch: [String] = [], ct = 0.0
        let clean = sing(&cf, &ch, "shes thankful in every season so why would she stop now she cant she cant she cant stop she cant stop she cant she cant she cant stop she cant stop spirit is my", &ct)
        check("230.cleanEverySlide", clean == [2, 3, 4, 5, 6])
        // The operator moves it: it follows from there.
        var o = VocalFollower(slides: song, index: 1)
        _ = feed(&o, "spirit is my")
        o.moved(to: 5)
        check("222.operatorWins", o.index == 5 && o.progress == 0)
    }


    /// The MIDI note map, the presentation API compatibility port and ProPresenter follow's parsing (
    /// Brought to the public app), with their safety: all off in a new library, the API port answers
    /// only its own paths and refuses web pages, and Claude can't switch the port on.
    private static func compatibility(_ check: (String, Bool) -> Void) async {
        let store = Store.shared, live = Live.shared
        let fresh = ControlSettings()
        check("compat.offByDefault", !fresh.midiMap.enabled && !fresh.proPresenterAPIEnabled && !fresh.proPresenterFollow)
        if let d = "{}".data(using: .utf8), let c = try? JSONDecoder().decode(ControlSettings.self, from: d) {
            check("compat.offWhenMissing", !c.midiMap.enabled && !c.proPresenterAPIEnabled && !c.proPresenterFollow)
        } else { check("compat.offWhenMissing", false) }
        let keep = store.show.control
        let keepMacros = store.show.macros, keepCollections = store.show.macroCollections, keepPlaylists = store.show.playlists

        // MIDI map
        let song = Presentation(name: "Compat Test Song", kind: .song, groups: [SlideGroup(name: "Verse", color: .white, slides: [.text("one"), .text("two"), .text("three")])])
        store.update(song)
        let pl = Playlist(name: "Compat Test", items: [PlaylistItem(kind: .header("Worship")), PlaylistItem(kind: .presentation(song.id))])
        let m1 = Macro(name: "Compat A", actions: [.stageMessage("A ran")])
        let m2 = Macro(name: "Compat B", actions: [.stageMessage("B ran")])
        store.editShow { s in
            s.playlists.append(pl); s.macros += [m1, m2]
            s.macroCollections = [ItemCollection(name: "Reversed", items: [m2.id, m1.id])]
            s.control.midiMap = MIDIMap()
        }
        func note(_ n: Int, _ v: Int, ch: Int = 2) -> Bool {
            MIDIMapRunner.handle(MIDIService.Message(kind: .noteOn, channel: ch, number: n, value: v), source: "test")
        }
        check("compat.midiOffIgnored", !note(100, 127))
        store.editShow { $0.control.midiMap.enabled = true }
        check("compat.midiWrongChannel", !note(100, 127, ch: 1))
        check("compat.midiNoteOffIgnored", !note(100, 0))
        _ = note(117, store.playlistNumber(pl.id) ?? 0); _ = note(118, 2); _ = note(119, 3)
        try? await Task.sleep(nanoseconds: 200_000_000)
        check("compat.midiTriggersSlide", live.slide?.presentationID == song.id && live.slide?.index == 2)
        _ = note(101, 127)
        check("compat.midiClearSlide", live.slide == nil)
        _ = note(126, 1); _ = note(127, 1)
        try? await Task.sleep(nanoseconds: 200_000_000)
        check("compat.midiMacroByCollection", live.stageMessage == "B ran")
        check("compat.midiMissingHandled", note(127, 50))
        store.editShow { $0.control.midiMap.channel = 5; $0.control.midiMap.notes["clearAll"] = 60 }
        check("compat.midiRemapped", note(60, 127, ch: 5) && !note(100, 127, ch: 5))

        // Presentation API port
        func req(_ path: String, method: String = "GET", headers: [String: String] = [:]) -> HTTPResponse {
            PresentationAPI.serve(HTTPRequest(method: method, path: path, query: [:], headers: headers, body: Data()))
        }
        check("compat.apiVersion", req("/version").status == 200)
        check("compat.apiNoRemoteAPI", req("/api/status").status == 404 && req("/remote").status == 404)
        check("compat.apiRefusesWebPages", req("/v1/trigger/next", headers: ["origin": "https://evil.example", "host": "127.0.0.1:50001"]).status == 403
              && req("/v1/trigger/next", headers: ["host": "evil.example"]).status == 403
              && req("/v1/trigger/next", headers: ["sec-fetch-site": "cross-site"]).status == 403)
        check("compat.apiTriggersSlide", req("/v1/presentation/\(song.id.uuidString)/1/trigger").status == 204 && live.slide?.index == 1)
        check("compat.apiStatusSlide", String(decoding: req("/v1/status/slide").body, as: UTF8.self).contains("two"))
        check("compat.apiGroup", req("/v1/presentation/Compat Test Song/group/verse/trigger").status == 204 && live.slide?.index == 0)
        check("compat.apiMacro", req("/v1/macro/Compat A/trigger").status == 204)
        live.perform(.clearAll, source: "test")
        store.editShow { $0.control.proPresenterAPIEnabled = false }
        _ = await AssistantTools.run("set_object", ["kind": "control", "object": ["proPresenterAPIEnabled": true, "proPresenterAPIPort": 1234]]) { _ in true }
        check("compat.aiCantOpenAPI", !store.show.control.proPresenterAPIEnabled && store.show.control.proPresenterAPIPort != 1234)

        // ProPresenter follow: reading the published API's answers
        let version = Data(#"{"name":"ProPresenter","host_description":"ProPresenter 21.4","api_version":"v1"}"#.utf8)
        check("compat.followReadsVersion", ProPresenterMirror.version(version)?.contains("ProPresenter") == true)
        check("compat.followNothingLive", ProPresenterMirror.live(Data(#"{"presentation_index":null}"#.utf8)) == nil)

        store.delete(song.id)
        store.editShow { s in s.control = keep; s.macros = keepMacros; s.macroCollections = keepCollections; s.playlists = keepPlaylists }
    }

}
#endif
