import Foundation

/// The assistant's design tools: graphics drawn on this Mac (`Designer`), and
/// dressing a whole service by the media rules.
@MainActor
enum DesignTools {
    typealias Outcome = AssistantTools.Outcome

    nonisolated(unsafe) static let definitions: [[String: Any]] = {
        func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String] = []) -> [String: Any] {
            ["name": name, "description": description, "eager_input_streaming": true,
             "input_schema": ["type": "object", "properties": props, "required": required]]
        }
        let str: [String: Any] = ["type": "string"]
        let palettes = Designer.palettes.map(\.name).joined(separator: ", ")
        return [
            tool("design_graphic", """
                Draw a graphic on this Mac (no image service): \
                motion (a seamless 20 s worship loop for songs, about a minute to render), \
                background (a message's still background in the series' colors), \
                title (a series title card), lower_third (a transparent stream bar), \
                card (an announcement: eyebrow, title, one to three lines of details), \
                verse (a centered verse with its reference, for the offering). \
                Palettes: \(palettes); or give base, accent and light colors for a series. \
                Use only real details from the church on cards. The file goes in the media bin, \
                and attach_to puts it on a slide.
                """,
                 ["kind": ["type": "string", "enum": ["motion", "background", "title", "lower_third", "card", "verse"]],
                  "palette": ["type": "string", "description": "A palette name; for a series, its name once colors are given"],
                  "colors": ["type": "object", "properties": ["base": str, "accent": str, "light": str],
                             "description": "#RRGGBB backdrop, accent and light colors, for a new series look"],
                  "name": ["type": "string", "description": "File name; defaults from the title"],
                  "series": ["type": "string", "description": "Series or sermon name, for background, title and lower_third"],
                  "eyebrow": ["type": "string", "description": "Small line above the title: TODAY, THIS WEEK, a date"],
                  "title": str, "subtitle": str, "reference": ["type": "string", "description": "Scripture reference"],
                  "lines": ["type": "array", "items": str, "description": "Card details, most important first"],
                  "verse": ["type": "string", "description": "Verse text for a verse card, quotes included"],
                  "label": ["type": "string", "description": "Small label on a lower third bar"],
                  "attach_to": ["type": "object", "properties": [
                      "presentation": str,
                      "slide": ["type": "integer", "description": "1 based, play order"]]]],
                 ["kind"]),
            tool("dress_service", """
                Put media on a service by Churchfront's rules, filling only what is missing: \
                each song gets its own motion loop on its first slide (it stays on the media layer \
                until replaced); each message gets a still background in its series' colors on its \
                second slide (and a title card on the first when it has none); announcements loop. \
                Loops already in the media folder are reused; missing ones are rendered.
                """,
                 ["playlist": ["type": "string", "description": "Name or id; omit for the upcoming service"],
                  "series": ["type": "string", "description": "The message's series name, for its graphics"],
                  "palette": ["type": "string", "description": "Palette for the message's graphics"],
                  "colors": ["type": "object", "properties": ["base": str, "accent": str, "light": str]]]),
        ]
    }()

    static func handles(_ name: String) -> Bool { ["design_graphic", "dress_service", "playback", "import_propresenter", "bible", "planning_center", "praisecharts", "broadcast"].contains(name) }

    static func run(_ name: String, _ input: [String: Any]) async throws -> Outcome {
        switch name {
        case "playback": return try SyncTools.run(input)
        case "bible": return try BibleTools.run(input)
        case "planning_center": return try await PlanningCenterTools.run(input)
        case "praisecharts": return try await PraiseChartsTools.run(input)
        case "broadcast": return try BroadcastTools.run(input)
        case "import_propresenter":
            let r = try await ProPresenterLive.run(playlists: input["playlists"] as? Bool ?? true, timers: input["timers"] as? Bool ?? true,
                                                   messages: input["messages"] as? Bool ?? true, port: input["port"] as? Int)
            return Outcome(text: r.lines.joined(separator: "\n"), summary: "Brought over ProPresenter's setup")
        case "design_graphic": return try await design(input)
        default: return try await dress(input)
        }
    }

    // MARK: design_graphic

    static func palette(_ input: [String: Any], fallback: String) -> Designer.Palette {
        let named = input["palette"] as? String
        if let c = input["colors"] as? [String: Any], let base = Designer.hex(c["base"] as? String),
           let accent = Designer.hex(c["accent"] as? String) {
            let light = Designer.hex(c["light"] as? String) ?? 0xF4E3C6
            return Designer.palette(name: named ?? (input["series"] as? String) ?? "Custom", base: base, accent: accent, light: light)
        }
        return Designer.palette(named) ?? Designer.palette(input["series"] as? String) ?? Designer.palette(fallback)!
    }

    static func design(_ input: [String: Any]) async throws -> Outcome {
        let kind = input["kind"] as? String ?? ""
        let s = { (k: String) in (input[k] as? String)?.trimmingCharacters(in: .whitespaces) }
        let title = s("title") ?? ""
        let series = s("series").flatMap { $0.isEmpty ? nil : $0 } ?? title
        let name = s("name").flatMap { $0.isEmpty ? nil : $0 }
        let url: URL
        switch kind {
        case "motion":
            url = try await Designer.motion(palette(input, fallback: "Holy Light"))
        case "background":
            guard !series.isEmpty else { throw AssistantTools.ToolError(message: "A background needs the series name.") }
            url = try Designer.background(series: series, name: name, palette: palette(input, fallback: "Mary and Martha"))
        case "title":
            guard !series.isEmpty else { throw AssistantTools.ToolError(message: "A title card needs the series name.") }
            url = try Designer.title(series: series, title: title, name: name, eyebrow: s("eyebrow"), subtitle: s("subtitle"), reference: s("reference"),
                                     palette: palette(input, fallback: "Mary and Martha"))
        case "lower_third":
            let name = s("name") ?? (series.isEmpty ? "Stream Lower Third" : "\(series) - Lower Third")
            url = try Designer.lowerThird(name: name, label: s("label"), palette: palette(input, fallback: "Holy Light"))
        case "card":
            guard !title.isEmpty else { throw AssistantTools.ToolError(message: "A card needs a title.") }
            url = try Designer.card(name: s("name") ?? "Card - \(title)", eyebrow: s("eyebrow"), title: title,
                                    lines: (input["lines"] as? [String]) ?? [], palette: palette(input, fallback: "Holy Light"))
        case "verse":
            guard let v = s("verse"), !v.isEmpty, let r = s("reference"), !r.isEmpty else {
                throw AssistantTools.ToolError(message: "A verse card needs the verse and its reference.")
            }
            url = try Designer.verse(name: s("name") ?? "Verse - \(r)", eyebrow: s("eyebrow"), verse: v, reference: r,
                                     palette: palette(input, fallback: "Holy Light"))
        default:
            throw AssistantTools.ToolError(message: "Kind must be motion, background, title, lower_third, card or verse.")
        }
        let media = try AssistantTools.mediaRef(url.path)
        var note = "Made \(url.lastPathComponent) (\(url.path))."
        if let attach = input["attach_to"] as? [String: Any], attach["presentation"] != nil {
            var p = try AssistantTools.presentation(attach["presentation"])
            AssistantTools.applyMedia(&p, media, slides: [(attach["slide"] as? Int) ?? 1])
            Store.shared.update(p)
            note += " Put on \(p.name), slide \((attach["slide"] as? Int) ?? 1)."
        }
        return Outcome(text: note, summary: "Made \(url.lastPathComponent)")
    }

    // MARK: dress_service

    static func dress(_ input: [String: Any]) async throws -> Outcome {
        let store = Store.shared
        let pl: Playlist
        if let v = input["playlist"] as? String, !v.isEmpty { pl = try AssistantTools.playlist(v) }
        else if let c = store.currentPlaylist { pl = c }
        else { throw AssistantTools.ToolError(message: "There is no playlist yet.") }

        var report: [String] = []
        let ids: [UUID] = pl.items.compactMap { if case .presentation(let id) = $0.kind { return id } else { return nil } }
        var seen = Set<UUID>()
        let items = ids.filter { seen.insert($0).inserted }.compactMap { store.presentation($0) }

        // Songs: one loop each, first slide only. Loops already used in this set are skipped.
        let songs = items.filter { $0.kind == .song }
        var used = Set(songs.compactMap { $0.ordered().first?.slide.media?.name })
        let seriesNames = Set(items.filter { $0.kind == .message }.map { Designer.safeName($0.name) + ".mov" })
        let songPalettes = Designer.palettes.filter { !seriesNames.contains(Designer.safeName($0.name) + ".mov") && Designer.palette($0.name) != nil && $0.name != "Mary and Martha" }
        func existingLoops() -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: Designer.motionDir.path)) ?? [])
                .filter { $0.hasSuffix(".mov") && !$0.hasPrefix(".") && !seriesNames.contains($0) }.sorted()
        }
        for song in songs {
            guard let first = song.ordered().first, first.slide.media == nil else { continue }
            var file = existingLoops().first { !used.contains($0) }
            if file == nil, let pal = songPalettes.first(where: { !used.contains(Designer.safeName($0.name) + ".mov") }) {
                file = try await Designer.motion(pal).lastPathComponent
            }
            guard let file else { report.append("\(song.name): no loop left to give it"); continue }
            used.insert(file)
            var p = song
            AssistantTools.applyMedia(&p, try AssistantTools.mediaRef(Designer.motionDir.appendingPathComponent(file).path), slides: [1])
            store.update(p)
            report.append("\(song.name): \(file) on slide 1")
        }

        // Messages: still graphics only.
        for msg in items where msg.kind == .message {
            let order = msg.ordered()
            guard !order.isEmpty else { continue }
            let series = (input["series"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? msg.name
            let pal = palette(input.merging(["series": series]) { a, _ in a }, fallback: "Mary and Martha")
            var p = msg
            if order[0].slide.media == nil {
                let made = Designer.graphicsDir.appendingPathComponent(Designer.safeName("\(series) - Title") + ".png")
                let url = FileManager.default.fileExists(atPath: made.path) ? made
                    : try Designer.title(series: series, eyebrow: "A Sunday Message", subtitle: nil, reference: nil, palette: pal)
                AssistantTools.applyMedia(&p, try AssistantTools.mediaRef(url.path), slides: [1])
                report.append("\(msg.name): title card on slide 1 (\(url.lastPathComponent))")
            }
            let later = order.dropFirst()
            if let second = later.first {
                let hasMotion = later.contains { $0.slide.media?.kind == .video }
                if second.slide.media == nil || hasMotion {
                    let made = Designer.graphicsDir.appendingPathComponent(Designer.safeName("\(series) - Background") + ".png")
                    let url = FileManager.default.fileExists(atPath: made.path) ? made : try Designer.background(series: series, palette: pal)
                    let still = try AssistantTools.mediaRef(url.path)
                    for ps in later where ps.slide.media?.kind == .video {
                        AssistantTools.applyMedia(&p, nil, slides: [ps.index + 1])
                    }
                    AssistantTools.applyMedia(&p, still, slides: [2])
                    report.append("\(msg.name): still background on slide 2 (\(url.lastPathComponent))" + (hasMotion ? ", motion removed" : ""))
                }
            }
            store.update(p)
        }

        // Announcements loop on their own.
        for a in items where a.kind == .announcement {
            var p = a
            var changed = !p.loops
            p.loops = true
            for gi in p.groups.indices { for si in p.groups[gi].slides.indices where p.groups[gi].slides[si].autoAdvance == nil {
                p.groups[gi].slides[si].autoAdvance = 10; changed = true
            } }
            if changed { store.update(p); report.append("\(a.name): loops, 10 s a slide where none was set") }
            let bare = a.ordered().filter { $0.slide.media == nil }.map { $0.slide.label.isEmpty ? $0.group.name : $0.slide.label }
            if !bare.isEmpty { report.append("\(a.name): no card yet for \(bare.joined(separator: ", ")); make them with design_graphic card from the real details") }
        }

        if report.isEmpty { report.append("Everything already had its media.") }
        return Outcome(text: "\(pl.name):\n" + report.joined(separator: "\n"), summary: "Dressed \(pl.name)")
    }
}

/// Churchfront Sync for the assistant: what the playback app is doing, and a
/// song's timing.
@MainActor
enum SyncTools {
    typealias Outcome = AssistantTools.Outcome

    nonisolated(unsafe) static let definitions: [[String: Any]] = [[
        "name": "import_propresenter", "eager_input_streaming": true,
        "description": "With ProPresenter open on this Mac, bring over its playlists (items matched to the library by name; songs missing here are imported from ProPresenter's files), timers and messages. ProPresenter is only read. Playlists and timers already here by name are left alone.",
        "input_schema": ["type": "object", "properties": [
            "playlists": ["type": "boolean"], "timers": ["type": "boolean"], "messages": ["type": "boolean"],
            "port": ["type": "integer", "description": "ProPresenter's network port, when its setting can't be read"]]],
    ], [
        "name": "playback", "eager_input_streaming": true,
        "description": """
            Churchfront Sync: slides that follow a playback app's tracks. status shows the connected app, \
            song, section and playhead. record starts or stops recording timing (each slide the operator \
            fires while the track plays saves its time). set_timing gives a song's slide times directly, \
            as [{slide, time}] with slides numbered in play order and times in seconds. clear_timing \
            removes them. follow turns following on or off. time_from_audio listens to the song's audio \
            on this Mac (paths: its stem folder, its original recording, or both; vocal stems and the recording \
            are heard, click, guide and instruments skipped) and times every slide to where it is sung; it runs \
            in the background and reports in the log. With no paths it uses Churchfront Tracks' copy of the \
            loaded song when Churchfront Tracks runs on this Mac.
            """,
        "input_schema": ["type": "object", "properties": [
            "action": ["type": "string", "enum": ["status", "record", "set_timing", "clear_timing", "follow", "time_from_audio", "slides_from_audio", "words_checked"]],
            "title": ["type": "string", "description": "For slides_from_audio: the song's title (a new song; an existing one of that name is replaced only with replace true)"],
            "ccli": ["type": "string", "description": "For slides_from_audio: the song's CCLI number"],
            "key": ["type": "string", "description": "For slides_from_audio: the key it is played in"],
            "clean_up": ["type": "boolean", "description": "For slides_from_audio: ask Claude to tidy the heard words (default false; the API declines to write out song lyrics)"],
            "replace": ["type": "boolean", "description": "For slides_from_audio: replace a song of the same name"],
            "sections": ["type": "array", "items": ["type": "object", "properties": ["name": ["type": "string"], "start": ["type": "number"], "end": ["type": "number"]]], "description": "For slides_from_audio: the song's sections in track time; omit to take Churchfront Tracks' for a song of that title, else found from the gaps in the singing"],
            "on": ["type": "boolean"],
            "services_from_director": ["type": "boolean", "description": "With follow: Churchfront Tracks' setlists fill the Worship section of matching services"],
            "make_slides_from_audio": ["type": "boolean", "description": "With follow: a Churchfront Tracks song with no slides here gets them made from its stems"],
            "director_address": ["type": "string", "description": "With follow: Churchfront Tracks' IP address when Bonjour can't find it (another VLAN); empty for automatic"],
            "presentation": ["type": "string", "description": "For set_timing and clear_timing; defaults to the playing song"],
            "paths": ["type": "array", "items": ["type": "string"], "description": "For time_from_audio"],
            "timing": ["type": "array", "items": ["type": "object", "properties": [
                "slide": ["type": "integer"], "time": ["type": "number"]]]],
        ], "required": ["action"]],
    ]]

    static func run(_ input: [String: Any]) throws -> Outcome {
        let sync = PlaybackSync.shared
        switch input["action"] as? String ?? "status" {
        case "record":
            sync.recording = input["on"] as? Bool ?? !sync.recording
            return Outcome(text: sync.recording ? "Recording timing for \(sync.song ?? "the next song")." : "Stopped recording.")
        case "follow":
            let on = input["on"] as? Bool ?? true
            Store.shared.editShow { $0.control.followPlayback = on }
            if let v = input["services_from_director"] as? Bool { Store.shared.editShow { $0.control.syncServicesWithDirector = v } }
            if let v = input["make_slides_from_audio"] as? Bool { Store.shared.editShow { $0.control.makeSlidesFromAudio = v } }
            if let v = input["director_address"] as? String { Store.shared.editShow { $0.control.directorAddress = v.trimmingCharacters(in: .whitespaces) } }
            return Outcome(text: on ? "Slides follow the tracks." : "Slides no longer follow the tracks.")
        case "time_from_audio":
            var p: Presentation
            if let v = input["presentation"] as? String, !v.isEmpty { p = try AssistantTools.presentation(v) }
            else if let id = sync.presentationID, let found = Store.shared.presentation(id) { p = found }
            else { throw AssistantTools.ToolError(message: "Name the presentation; no song is playing.") }
            var urls = (input["paths"] as? [String] ?? []).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            if urls.isEmpty, let f = DirectorFeed.shared.songFolder { urls = [f] }
            guard !urls.isEmpty else { throw AssistantTools.ToolError(message: "Give the song's stem folder or recording.") }
            let id = p.id, bpm = sync.presentationID == p.id ? sync.bpm : nil
            LyricTiming.running += 1
            Task { @MainActor in
                defer { LyricTiming.running -= 1 }
                do { _ = try await LyricTiming.run(presentation: id, picked: urls, bpm: bpm) { _ in } }
                catch { Live.shared.log("Timing: \(error.localizedDescription)") }
            }
            return Outcome(text: "Listening to \(p.name)'s audio; the timing saves when it's done (about a quarter of the song's length or less).")
        case "slides_from_audio":
            let title = (input["title"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { throw AssistantTools.ToolError(message: "Give the song's title.") }
            let paths = (input["paths"] as? [String] ?? []).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            guard !paths.isEmpty else { throw AssistantTools.ToolError(message: "Give the song's recording, its stem folder, or both.") }
            if let old = Store.shared.presentations.first(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame }), input["replace"] as? Bool != true {
                throw AssistantTools.ToolError(message: "\(old.name) is already in the library. Say replace to make it again from the audio.")
            }
            func num(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }
            var secs = (input["sections"] as? [[String: Any]] ?? []).compactMap { d -> SlidesFromAudio.Section? in
                guard let n = d["name"] as? String, let s = num(d["start"]) else { return nil }
                return SlidesFromAudio.Section(name: n, start: s, end: num(d["end"]) ?? .infinity)
            }
            if secs.isEmpty { secs = DirectorFeed.shared.sections(forTitle: title) }
            let replaceID = input["replace"] as? Bool == true ? Store.shared.presentations.first(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame })?.id : nil
            let ccli = input["ccli"] as? String, key = input["key"] as? String, clean = input["clean_up"] as? Bool ?? false
            SlidesFromAudio.running += 1
            Task { @MainActor in
                defer { SlidesFromAudio.running -= 1 }
                do {
                    if let r = replaceID { Store.shared.delete(r) }
                    _ = try await SlidesFromAudio.make(title: title, picked: paths, sections: secs, ccli: ccli, key: key, cleanUp: clean)
                } catch { Live.shared.log("Slides from audio: \(error.localizedDescription)") }
            }
            return Outcome(text: "Listening to \(title)'s audio to make its slides; it shows up in the library when done, marked to check the words (about a minute).")
        case "words_checked":
            var p = try AssistantTools.presentation(input["presentation"] as? String ?? "")
            p.reviewNote = nil
            Store.shared.update(p)
            return Outcome(text: "Marked \(p.name)'s words as checked.")
        case "set_timing", "clear_timing":
            var p: Presentation
            if let v = input["presentation"] as? String, !v.isEmpty { p = try AssistantTools.presentation(v) }
            else if let id = sync.presentationID, let found = Store.shared.presentation(id) { p = found }
            else { throw AssistantTools.ToolError(message: "Name the presentation; no song is playing.") }
            if input["action"] as? String == "clear_timing" {
                p.timeline = []
                Store.shared.update(p)
                return Outcome(text: "Cleared \(p.name)'s timing.")
            }
            let rows = input["timing"] as? [[String: Any]] ?? []
            var cues: [SlideCue] = []
            for r in rows {
                guard let n = (r["slide"] as? Int) ?? (r["slide"] as? Double).map(Int.init),
                      let t = (r["time"] as? Double) ?? (r["time"] as? Int).map(Double.init),
                      let (sid, occ) = p.occurrence(at: n - 1) else { continue }
                cues.append(SlideCue(slideID: sid, occurrence: occ, time: t))
            }
            p.timeline = cues
            Store.shared.update(p)
            return Outcome(text: "\(p.name): \(cues.count) slides timed.")
        default:
            var d: [String: Any] = ["connected": sync.directors + sync.peers, "playing": sync.playing, "position": (sync.position * 10).rounded() / 10,
                                    "follow": Store.shared.show.control.followPlayback, "recording": sync.recording, "listening": sync.status,
                                    "recent_messages": sync.recent]
            if let s = sync.song { d["song"] = s }
            if let s = sync.section { d["section"] = s }
            if let id = sync.presentationID, let p = Store.shared.presentation(id) {
                d["presentation"] = p.name
                d["timed_slides"] = p.timedOrder().count
            }
            return Outcome(text: AssistantTools.json(d))
        }
    }
}
