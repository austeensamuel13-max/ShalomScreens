import Foundation
import AppKit

/// What Claude can do in the app. Each tool reads or edits the library, the
/// show or the live screens through the same Store and Live the buttons use.
@MainActor
enum AssistantTools {
    // MARK: Definitions

    nonisolated(unsafe) static let definitions: [[String: Any]] = {
        func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String] = []) -> [String: Any] {
            ["name": name, "description": description, "eager_input_streaming": true,
             "input_schema": ["type": "object", "properties": props, "required": required]]
        }
        let str: [String: Any] = ["type": "string"]
        let int: [String: Any] = ["type": "integer"]
        let bool: [String: Any] = ["type": "boolean"]
        let slide: [String: Any] = ["type": "object", "properties": [
            "text": ["type": "string", "description": "The words on the slide. Use \\n between lines."],
            "label": str, "notes": ["type": "string", "description": "Notes for the stage display"],
            "auto_advance_seconds": ["type": "number"],
        ], "required": ["text"]]
        let groups: [String: Any] = ["type": "array", "items": ["type": "object", "properties": [
            "name": ["type": "string", "description": "Verse 1, Chorus, Bridge, Title, Scripture, Point 1 ..."],
            "id": ["type": "string", "description": "Updating: the group's id from get_presentation, so a renamed group keeps its place in every arrangement"],
            "slides": ["type": "array", "items": slide],
        ], "required": ["name", "slides"]]]
        let item: [String: Any] = ["type": "object", "properties": [
            "header": ["type": "string", "description": "A section header such as Worship or Message"],
            "color": ["type": "string", "description": "With header: its color, #RRGGBB"],
            "placeholder": ["type": "string", "description": "A slot to fill later, such as Song Placeholder"],
            "presentation": ["type": "string", "description": "Presentation id or exact name"],
            "media": ["type": "string", "description": "Path of a media file in the media bin"],
        ]]
        return [
            tool("get_show", "What is set up, short: the current playlist with its items, other playlists, the presentations in it, names of themes, looks, screens, macros, timers, messages and props, counts, and what is live. section gives one part in full: presentations, playlists, screens (outputs, canvases, displays, Blackmagic, NDI), media, activity, or all; query filters presentations and media by name. For what the operator has open, get_now is smaller.",
                 ["section": ["type": "string", "enum": ["summary", "presentations", "playlists", "screens", "media", "activity", "all"]],
                  "query": ["type": "string", "description": "With presentations or media: only names containing this"]]),
            tool("get_presentation", "The full slides of one presentation, in play order, with group names, labels, notes and media. detail: true adds each slide's id, section id, chords and cues (actions, as edit_slides takes them) and the full background.",
                 ["presentation": ["type": "string", "description": "Id or name"], "detail": ["type": "boolean"]], ["presentation"]),
            tool("search_library", "Find presentations whose name or slide text contains the query.", ["query": str], ["query"]),
            tool("create_presentation", "Make a new song, sermon, announcement loop or scripture presentation. Keep lyric slides to two to four short lines. Returns its id.",
                 ["name": str,
                  "kind": ["type": "string", "enum": PresentationKind.allCases.map(\.rawValue)],
                  "theme": ["type": "string", "description": "Theme id or name; the default fits the kind"],
                  "groups": groups,
                  "arrangement": ["type": "array", "items": str, "description": "Group names in the order they are sung, repeats allowed"],
                  "loop": ["type": "boolean", "description": "Loop back to the start (announcements)"],
                  "ccli_song_number": str, "author": str],
                 ["name", "kind", "groups"]),
            tool("update_presentation", "Change a presentation. Any field given replaces the old one. Groups are the song's sections as written, once each (get_presentation lists them); a group keeps its identity when its name or id is unchanged, so fixing words keeps every saved arrangement. A removed group leaves the arrangements; a new one is in none until an arrangement places it.",
                 ["presentation": str, "name": str,
                  "kind": ["type": "string", "enum": PresentationKind.allCases.map(\.rawValue)],
                  "theme": str, "groups": groups,
                  "arrangement": ["type": "array", "items": str, "description": "Group names in the order they are sung, repeats allowed. Saved as the Assistant arrangement and chosen; other saved arrangements stay"],
                  "clear_arrangements": ["type": "boolean", "description": "Delete every saved arrangement so the groups play as written. Only when the operator asks for it"],
                  "loop": bool,
                  "stream_theme": ["type": "string", "description": "Theme for screens whose look sets a lower third (the stream), or empty to use the look's"],
                  "intro": ["type": "string", "enum": ["auto", "words", "blank"], "description": "With playback: first words from the top of the track, blank until just before the singing, or automatic (words when the singing starts within 8 s)"]],
                 ["presentation"]),
            tool("delete_presentation", "Move a presentation to the Trash. The operator is asked to confirm.", ["presentation": str], ["presentation"]),
            tool("create_playlist", "Make a service order (playlist) from headers (with an optional color), placeholders, presentations and media.",
                 ["name": str, "date": ["type": "string", "description": "YYYY-MM-DD"],
                  "items": ["type": "array", "items": item]], ["name", "items"]),
            tool("edit_playlist", "Change one item of a playlist without resending the rest, safe during a service (what is on screen stays put). insert puts item at a position; move and remove take an item. Positions and items: a 1 based number as get_show lists items, \"live\" (the item on screen now), or an item's name. Example, a song added to sing next: {\"playlist\": \"Sunday\", \"insert\": {\"presentation\": \"Way Maker\"}, \"after\": \"live\"}.",
                 ["playlist": ["type": "string", "description": "Id or name; default the playlist on screen or open"],
                  "insert": item,
                  "move": ["type": "string", "description": "The item to move"],
                  "remove": ["type": "string", "description": "The item to take out"],
                  "after": ["type": "string", "description": "For insert or move: put it after this item (\"live\" for next)"],
                  "before": ["type": "string", "description": "For insert or move: put it before this item"],
                  "label": ["type": "string", "description": "For insert: a title shown in the playlist instead of the presentation's"]]),
            tool("update_playlist", "Replace a playlist's name or items. Items that stay keep their place on screen; for one change during a service use edit_playlist.",
                 ["playlist": ["type": "string", "description": "Id or name"], "name": str,
                  "items": ["type": "array", "items": item]], ["playlist"]),
            tool("set_theme", "Create a theme, or change one with the same name. Colors are #RRGGBB or #RRGGBBAA.",
                 ["name": str, "font": ["type": "string", "description": "Font family installed on this Mac"],
                  "weight": ["type": "integer", "description": "100 to 900"], "size": ["type": "number", "description": "Points on a 1920 by 1080 canvas"],
                  "color": str, "align": ["type": "string", "enum": ["left", "center", "right"]],
                  "vertical": ["type": "string", "enum": ["top", "middle", "bottom"]],
                  "uppercase": bool, "shadow": bool, "outline": ["type": "number"],
                  "background": ["type": "string", "description": "#RRGGBB, or #00000000 to sit over the media layer"],
                  "background_media": ["type": "string", "description": "Path of an image or video in the media bin, or empty to remove"],
                  "text_box": ["type": "object", "properties": ["x": int, "y": int, "w": int, "h": int],
                               "description": "Where text sits on the 1920 by 1080 canvas"]],
                 ["name"]),
            tool("generate_graphic", "Make an image with OpenAI (sermon title art, a worship background, an announcement graphic). It is added to the media bin. Describe the look in detail, and say whether text should be in the image; for backgrounds behind lyrics ask for no text and calm, low contrast areas.",
                 ["prompt": str, "name": ["type": "string", "description": "Short file name"],
                  "attach_to": ["type": "object", "properties": [
                      "presentation": str,
                      "slide": ["type": "integer", "description": "1 based, play order; omit for every slide"],
                      "theme": ["type": "string", "description": "Use as this theme's background instead"],
                  ]]],
                 ["prompt", "name"]),
            tool("set_slide_media", "Put a media bin file on slides of a presentation (it plays on the media layer when the slide goes live). Empty media removes it.",
                 ["presentation": str, "media": str,
                  "slides": ["type": "array", "items": int, "description": "1 based, play order; omit for every slide"]],
                 ["presentation", "media"]),
            tool("live", "Control the screens right now. One command per call, in plain words the app understands: next, previous, next item, previous item, clear all, clear slide, clear media, clear props, clear messages, logo, look <name>, macro <name>, prop <name>, message <name> key=value;key=value, hide message, stage <text>, hide stage, timer start|stop|pause|reset|restart [<name>], timer add|subtract <minutes> [<name>] (more or less time on a running countdown), stage layout <name> [on <screen>], outputs on|off|toggle, show mode on|off, edit mode, group <name>, go to <group>, slide <n>, item <n> [slide <m>], playlist <name> item <n> [slide <m>], presentation <name> [<n>], next item, previous item, media <bin item>, music <audio playlist>|next|stop|fade, stop music, clear audio, clear announcements, bible <reference>, ndi [source], camera [name], window <app>, pause, play, canvas <canvas> <media name> (media across the screens on a canvas, or one screen's own), canvas <canvas> clear. Which screens show a message, prop or the stage text is set by the look (set_look, or set_object look) and the stage layouts (set_object stage_layout).",
                 ["command": str], ["command"]),
            tool("open", "Show a presentation or playlist on the operator's screen (does not change what is live).",
                 ["presentation": str, "playlist": str]),
            tool("create_macro", "A button that runs several commands in order. Each command uses the same words as the live tool; \"wait 2\" pauses two seconds.",
                 ["name": str, "commands": ["type": "array", "items": str], "color": str], ["name", "commands"]),
            tool("create_message", "A message for the screens with {fields} filled in when shown, such as \"Parent of {Child}, please come to kids check in\". {Field=words} starts the field filled in, such as \"{Message=Owner of a }\" for a message the operator finishes.",
                 ["name": str, "template": str], ["name", "template"]),
            tool("create_timer", "A countdown, a countdown to a time of day, or an elapsed timer.",
                 ["name": str, "kind": ["type": "string", "enum": ["countdown", "countdownToTime", "elapsed", "toNextService"]],
                  "minutes": ["type": "number"], "time": ["type": "string", "description": "HH:MM, 24 hour, for countdownToTime"]],
                 ["name", "kind"]),
            tool("set_screen", "Add or change an output screen. Output is none, window, the name of a display, or blackmagic <n> (a DeckLink output by its number in get_show; add key to use that card's hardware keyer, fill on its first connector and key on its second), or blackmagic fill <n> key <m> (fill and key on two outputs, such as two connectors of a DeckLink Duo 2 or Quad 2; for lower thirds into an ATEM, set the ATEM's key to pre-multiplied), with an optional mode such as 1080p5994 (default 1080p2997), or ndi [name] (optionally with alpha), which sends the screen to the network as an NDI source. An NDI source or camera on the media layer is the live command \"ndi <source>\" or \"camera <name>\".",
                 ["name": str, "role": ["type": "string", "enum": ["audience", "stage"]], "output": str, "enabled": bool,
                  "width": ["type": "integer", "description": "The screen's size in pixels (default 1920 by 1080), such as 2064 by 1032 for a 2:1 LED wall"],
                  "height": ["type": "integer"],
                  "group": ["type": "array", "description": "Send this screen across several Blackmagic outputs (an LED wall fed by two or more): each part is a region of the screen in its pixels from the top left, sent at its own size in the top left corner of that output's signal. Give parts, or outputs alone to split the screen into equal slices across. [] clears it.", "items": ["type": "object", "properties": ["output": ["type": "integer", "description": "Blackmagic output number from get_show"], "x": ["type": "integer"], "y": ["type": "integer"], "w": ["type": "integer"], "h": ["type": "integer"], "mode": ["type": "string", "description": "Such as 1080p5994 (the default)"]], "required": ["output"]]],
                  "cuelights": ["type": "string", "enum": ["full", "words", "off"], "description": "How this screen is shared with Churchfront Lights on this Mac (its room view shows the picture, and lights can follow its colours). Every screen is shared, full picture, unless set: the full picture, the words only, or off"],
                  "shape": ["type": "object", "description": "Masks and edge blending. shows: whole, left or right (of two projectors, with overlap px); corner_radius; mask (PNG path, white shows); blend_left/right/top/bottom px; gamma. {} clears it.",
                            "properties": ["shows": ["type": "string", "enum": ["whole", "left", "right"]], "overlap": ["type": "number"],
                                           "corner_radius": ["type": "number"], "mask": str,
                                           "blend_left": ["type": "number"], "blend_right": ["type": "number"],
                                           "blend_top": ["type": "number"], "blend_bottom": ["type": "number"], "gamma": ["type": "number"]]]],
                 ["name"]),
            tool("set_canvas", "Add, change or remove a canvas: a media surface of any size that one or more screens show parts of, for one picture across several screens (three LED walls side by side) or different media on different screens. screens lists the screens on it, left to right; split gives each an equal slice across, or give each its own part (x, y, w, h from 0 to 1 of the canvas). A screen left out keeps its canvas; a screen with part \"none\" leaves the canvas. Play media on it with the live command canvas <name> <media>.",
                 ["name": str, "width": int, "height": int, "follows_main": ["type": "boolean", "description": "With nothing of its own playing, show the main media layer stretched across it (default true)"],
                  "spans": ["type": "boolean", "description": "True: media across the canvas's screens. False: each screen shows its own media, as if it weren't on the canvas (the live command span <canvas> on|off|toggle does this mid-service)"],
                  "screens": ["type": "array", "items": ["type": "object", "properties": [
                      "screen": str, "part": ["type": "object", "properties": ["x": ["type": "number"], "y": ["type": "number"], "w": ["type": "number"], "h": ["type": "number"]]]]]],
                  "split": bool, "delete": bool,
                  "play": ["type": "string", "description": "Media to play on the canvas now: a media bin name or a file path (added to the media bin); \"clear\" stops it"]],
                 ["name"]),
            tool("import_library", "Bring songs and sermons in from ProPresenter or lyric files. With no path, imports the ProPresenter workspace that is open on this Mac: its whole library and its playlists. A ProPresenter workspace folder does the same. Presentations and playlists already here by name are skipped. ProPresenter's own files are only read, never changed.",
                 ["path": ["type": "string", "description": "A .pro, .txt, .cho or .xml file, a folder, or a ProPresenter workspace folder; omit for the open ProPresenter workspace"]]),
            tool("collect_media", "Copy the images, videos and sounds the library uses (from ProPresenter's folders or anywhere else) into this library's own Media folder, point every slide at the copies, and add them to the media bin. The originals are left where they are.", [:]),
            tool("read_document", "Read the words in a document on this Mac: Pages, Word, RTF, PDF, text, or a Google Docs shortcut or link. Use it for sermon notes and scripts the operator points you to by path.",
                 ["path": ["type": "string", "description": "Full path to the file, or a docs.google.com link"]], ["path"]),
            tool("attach_chord_chart", "Add a chord chart to a song: a ChordPro .txt (MultiTracks, SongSelect) or a ProPresenter .pro that has chords (MultiTracks charts keep them there). Adds it to a song already in the library, so the stage display shows chords above the words. The chart is lined up with the song's slides line by line.",
                 ["presentation": str, "path": ["type": "string", "description": "Full path to the chart file; omit to find the song's chart in ProPresenter's libraries or the Chord Charts folder"]], ["presentation"]),
            tool("set_song_key", "Set the key a song is played in. The stage display transposes its chord chart to it; a song without a chart yet keeps the key for when one is added. Empty key returns to the chart's key.",
                 ["presentation": str, "key": ["type": "string", "description": "C, Db, D, Eb, E, F, F#, G, Ab, A, Bb or B"]], ["presentation", "key"]),
            tool("set_look", "Create or change a look (which layers each screen shows; called a mode in some older notes): for each audience screen, which layers it shows (media, slide, announcements, props (overlays), messages) and an optional theme.",
                 ["name": str,
                  "screens": ["type": "array", "items": ["type": "object", "properties": [
                      "screen": str, "layers": ["type": "array", "items": ["type": "string", "enum": Layer.allCases.map(\.rawValue)]],
                      "theme": str], "required": ["screen", "layers"]]]],
                 ["name", "screens"]),
        ] + SongTools.definitions + DesignTools.definitions + TransitionTools.definitions + SyncTools.definitions + BibleTools.definitions + PlanningCenterTools.definitions + PraiseChartsTools.definitions + BroadcastTools.definitions + ObjectTools.definitions + ConnectorTools.definitions
    }()

    /// What an MCP client reads at the start of every chat: everything but the setup tools,
    /// which setup_tools describes and batch runs.
    nonisolated(unsafe) static let listed: [[String: Any]] = definitions.filter { !ConnectorTools.setupOnly.contains($0["name"] as? String ?? "") }

    // MARK: Running

    struct Outcome {
        var text: String
        var isError = false
        var summary: String? = nil        // one line for the transcript
    }

    /// Every tool call goes through here. Security: text Claude reads (an imported document, song
    /// lyrics, a PDF) could carry instructions, so nothing Claude sets up may send anything off this Mac without the
    /// operator saying yes: a stream start or a new stream address, and any change that adds a new place macros or
    /// slide actions send to (HTTP, TCP, UDP or OSC). A no puts the library back as it was.
    static func run(_ name: String, _ input: [String: Any], confirm: (String) async -> Bool) async -> Outcome {
        if name == "broadcast" {
            let b = Broadcast.shared
            let server = (input["server"] as? String)?.trimmingCharacters(in: .whitespaces)
            let newServer = server.map { !$0.isEmpty && $0 != b.customServer } ?? false
            let starting = (input["action"] as? String) == "stream_start"
            if newServer || starting {
                var what: [String] = []
                if let server, newServer { what.append("set the stream address to \(server)") }
                if starting { what.append("start streaming this screen") }
                guard await confirm("Let Claude \(what.joined(separator: " and "))?") else {
                    return Outcome(text: "The operator said no. Nothing was changed.", summary: "Stream not started")
                }
            }
        }
        // A Director address typed in is trusted to drive the slides without NetAccess, so a new one needs a yes.
        if name == "playback", let addr = (input["director_address"] as? String)?.trimmingCharacters(in: .whitespaces),
           !addr.isEmpty, addr != Store.shared.show.control.directorAddress {
            guard await confirm("Let Claude follow Churchfront Tracks at \(addr)? That computer will be able to change the slides.") else {
                return Outcome(text: "The operator said no. Nothing was changed.", isError: true, summary: "Didn't set the Director address")
            }
        }
        let reads = name.hasPrefix("get_") || name.hasPrefix("search_") || ["read_document", "live", "open", "undo", "setup_tools"].contains(name)
        // Every tool that reads a file's contents back to Claude asks first for anything outside the usual
        // places (hidden folders, Library, system folders), whichever tool it goes through.
        let unusual = readPaths(name, input).filter { !DocumentText.isUsualPlace($0) }
        if !unusual.isEmpty {
            guard await confirm("Let Claude read \(unusual.joined(separator: ", "))?") else {
                return Outcome(text: "The operator said no.", isError: true, summary: "Didn't read it")
            }
        }
        let sendsBefore = reads ? [] : OutboundAudit.destinations(Store.shared)
        let snapshot = reads ? nil : Store.shared.snapshot()
        let outcome = await runTool(name, input, confirm: confirm)
        guard let snapshot, !outcome.isError else { return outcome }
        let added = OutboundAudit.destinations(Store.shared).subtracting(sendsBefore).sorted()
        guard !added.isEmpty else { return outcome }
        if await confirm("Claude's change sends to \(added.joined(separator: ", ")) when it runs. Keep it?") { return outcome }
        Store.shared.revertConnectorChange(to: snapshot)
        return Outcome(text: "The operator said no to sending to \(added.joined(separator: ", ")). The change was undone.", isError: true,
                       summary: "Undid a change that sent off this Mac")
    }

    /// The files a tool call would read and hand back to Claude (as text, slides, a chart or timing).
    static func readPaths(_ name: String, _ input: [String: Any]) -> [String] {
        func one(_ k: String) -> [String] {
            let v = (input[k] as? String ?? "").trimmingCharacters(in: .whitespaces)
            return v.isEmpty ? [] : [v]
        }
        switch name {
        case "read_document", "import_library", "attach_chord_chart": return one("path")
        case "playback": return (input["paths"] as? [String] ?? []).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        default: return []
        }
    }

    private static func runTool(_ name: String, _ input: [String: Any], confirm: (String) async -> Bool) async -> Outcome {
        let store = Store.shared
        // Each change a connector call makes is one undo step (Edit > Undo, or the undo tool): the library
        // as it stood before, put back in one go (a wrong AI edit mid-service comes straight back).
        let reads = name.hasPrefix("get_") || name.hasPrefix("search_") || ["read_document", "live", "open", "undo", "setup_tools"].contains(name)
        let before = reads || Store.connectorActing ? nil : store.snapshot()
        let wasActing = Store.connectorActing
        Store.connectorActing = true
        defer {
            Store.connectorActing = wasActing
            if let before { store.registerConnectorUndo(before, name: "Claude: \(name)") }
        }
        do {
            if ConnectorTools.handles(name) { return try await ConnectorTools.run(name, input, confirm: confirm) }
            if ObjectTools.handles(name) { return try await ObjectTools.run(name, input, confirm: confirm) }
            if DesignTools.handles(name) { return try await DesignTools.run(name, input) }
            if TransitionTools.handles(name) { return try TransitionTools.run(name, input) }
            if SongTools.handles(name) { return try SongTools.run(name, input) }
            switch name {
            case "get_show": return Outcome(text: json(try showView(input)))
            case "get_presentation":
                let p = try presentation(input["presentation"])
                return Outcome(text: json(detail(p, full: input["detail"] as? Bool ?? false)))
            case "search_library":
                let q = (input["query"] as? String ?? "").lowercased()
                let hits = store.presentations.filter {
                    $0.name.lowercased().contains(q) || $0.groups.contains { $0.slides.contains { $0.plainText.lowercased().contains(q) } }
                }
                return Outcome(text: json(hits.map { ["id": $0.id.uuidString, "name": $0.name, "kind": $0.kind.rawValue] }))
            case "create_presentation":
                var p = Presentation(name: input["name"] as? String ?? "Untitled", kind: PresentationKind(rawValue: input["kind"] as? String ?? "") ?? .other)
                p.themeID = theme(input["theme"])?.id   // none given: follows the type
                p.groups = groups(input["groups"], keeping: [])
                if let arr = input["arrangement"] as? [String] { setArrangement(&p, arr) }
                p.loops = input["loop"] as? Bool ?? (p.kind == .announcement)
                if let n = input["ccli_song_number"] as? String { p.ccli.songNumber = n }
                if let a = input["author"] as? String { p.ccli.author = a }
                timeLoop(&p)
                store.update(p)
                UIState.shared.presentationID = p.id
                let count = p.ordered().count
                return Outcome(text: json(["id": p.id.uuidString, "slides": count]), summary: "Made \(p.name), \(count) slides")
            case "update_presentation":
                var p = try presentation(input["presentation"])
                if let n = input["name"] as? String { p.name = n }
                if let k = input["kind"] as? String, let kind = PresentationKind(rawValue: k) { p.kind = kind }
                if let t = input["theme"], let th = theme(t) { p.themeID = th.id }
                let before = p
                var notes: [String] = []
                if input["groups"] != nil {
                    p.groups = groups(input["groups"], keeping: p.groups)
                    // Saved arrangements stay (a wording fix deleted them all); only
                    // sections that are gone leave them.
                    notes += keepArrangements(&p, before: before, placing: input["arrangement"] != nil)
                }
                if input["clear_arrangements"] as? Bool == true {
                    if !p.arrangements.isEmpty { notes.append("Deleted every arrangement (\(p.arrangements.map(\.name).joined(separator: ", "))); the groups play as written.") }
                    p.arrangements = []; p.arrangementID = nil
                }
                if let arr = input["arrangement"] as? [String] { setArrangement(&p, arr) }
                if let l = input["loop"] as? Bool { p.loops = l }
                if let st = input["stream_theme"] as? String { p.streamThemeID = st.isEmpty ? nil : theme(st)?.id }
                if let i = input["intro"] as? String { p.introMode = ["words", "blank"].contains(i) ? i : nil }
                timeLoop(&p)
                store.update(p)
                notes += dropStalePlaylistArrangements(p)
                var out: [String: Any] = ["id": p.id.uuidString, "slides": p.ordered().count]
                if !notes.isEmpty { out["notes"] = notes }
                return Outcome(text: json(out), summary: "Updated \(p.name)")
            case "delete_presentation":
                let p = try presentation(input["presentation"])
                guard await confirm("Move \(p.name) to the Trash?") else {
                    return Outcome(text: "The operator chose to keep it.", summary: "Kept \(p.name)")
                }
                if UIState.shared.presentationID == p.id { UIState.shared.presentationID = nil }
                store.delete(p.id)
                return Outcome(text: "Moved to the Trash.", summary: "Deleted \(p.name)")
            case "create_playlist":
                var pl = Playlist(name: input["name"] as? String ?? "Service")
                pl.date = (input["date"] as? String).flatMap(Self.day)
                pl.items = try items(input["items"])
                store.editShow { $0.playlists.append(pl) }
                UIState.shared.sidebar = .playlists
                UIState.shared.playlistID = pl.id
                return Outcome(text: json(["id": pl.id.uuidString, "items": pl.items.count]), summary: "Made playlist \(pl.name)")
            case "edit_playlist": return try editPlaylist(input)
            case "update_playlist":
                let pl = try playlist(input["playlist"])
                let newItems = input["items"] != nil ? Self.keepIDs(try items(input["items"]), from: pl.items) : nil
                store.editShow { s in
                    guard let i = s.playlists.firstIndex(where: { $0.id == pl.id }) else { return }
                    if let n = input["name"] as? String { s.playlists[i].name = n }
                    if let newItems { s.playlists[i].items = newItems }
                }
                return Outcome(text: "Saved.", summary: "Updated playlist \(pl.name)")
            case "set_theme": return try setTheme(input)
            case "generate_graphic": return try await generate(input)
            case "set_slide_media":
                var p = try presentation(input["presentation"])
                let path = input["media"] as? String ?? ""
                let media: MediaRef? = path.isEmpty ? nil : try mediaRef(path)
                applyMedia(&p, media, slides: input["slides"] as? [Int])
                store.update(p)
                return Outcome(text: "Saved.", summary: media == nil ? "Removed media from \(p.name)" : "Put \(media!.name) on \(p.name)")
            case "live":
                let cmd = input["command"] as? String ?? ""
                if let done = try liveExtra(cmd) {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    return Outcome(text: json(liveState()), summary: "Live: \(done)")
                }
                let actions = CommandParser.parse(cmd)
                guard !actions.isEmpty else { return Outcome(text: "The app does not understand \"\(cmd)\".", isError: true) }
                actions.forEach { Live.shared.perform($0, source: "assistant") }
                try? await Task.sleep(nanoseconds: 150_000_000)
                return Outcome(text: json(liveState()), summary: "Live: \(cmd)")
            case "open":
                if let p = input["presentation"], let pres = try? presentation(p) {
                    UIState.shared.presentationID = pres.id; UIState.shared.editing = false
                }
                if let q = input["playlist"], let pl = try? playlist(q) {
                    UIState.shared.sidebar = .playlists; UIState.shared.playlistID = pl.id
                }
                return Outcome(text: "Shown.")
            case "create_macro":
                let cmds = input["commands"] as? [String] ?? []
                var actions: [Action] = []
                var unknown: [String] = []
                for c in cmds {
                    let t = c.trimmingCharacters(in: .whitespaces)
                    if t.lowercased().hasPrefix("wait "), let s = Double(t.dropFirst(5).trimmingCharacters(in: .whitespaces)) {
                        actions.append(.wait(s)); continue
                    }
                    let a = CommandParser.parse(t)
                    if a.isEmpty { unknown.append(t) } else { actions += a }
                }
                guard unknown.isEmpty else { return Outcome(text: "Not understood: \(unknown.joined(separator: ", "))", isError: true) }
                var m = Macro(name: input["name"] as? String ?? "Macro", actions: actions)
                let color = (input["color"] as? String).flatMap(RGBA.init(hex:))
                if let c = color { m.color = c } else if let old = store.show.macros.first(where: { $0.name == m.name }) { m.color = old.color }
                // Saved again by name: the same macro, so slides, mappings and collections that fire it still do.
                store.editShow { s in Self.replaceByName(&s.macros, m) }
                return Outcome(text: "Saved with \(actions.count) steps.", summary: "Made macro \(m.name)")
            case "create_message":
                var m = MessageDef(name: input["name"] as? String ?? "Message", template: input["template"] as? String ?? "")
                if let old = store.show.messages.first(where: { $0.name == m.name }) { m.style = old.style; m.box = old.box; m.fill = old.fill }
                store.editShow { s in Self.replaceByName(&s.messages, m) }
                return Outcome(text: "Saved. Fields: \(m.tokens.joined(separator: ", "))", summary: "Made message \(m.name)")
            case "create_timer":
                var t = TimerDef(name: input["name"] as? String ?? "Timer")
                t.kind = TimerKind(rawValue: input["kind"] as? String ?? "") ?? .countdown
                if let m = input["minutes"] as? Double { t.duration = m * 60 }
                if let s = input["time"] as? String {
                    let f = DateFormatter(); f.dateFormat = "HH:mm"
                    if let d = f.date(from: s) { t.target = d }
                }
                store.editShow { s in Self.replaceByName(&s.timers, t) }
                return Outcome(text: "Saved.", summary: "Made timer \(t.name)")
            case "set_screen": return setScreen(input)
            case "set_canvas": return try setCanvas(input)
            case "set_look": return try setLook(input)
            case "set_song_key":
                var p = try presentation(input["presentation"])
                let k = (input["key"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                guard k.isEmpty || Transpose.keys.contains(k) || Transpose.pitch(k) != nil else { throw ToolError(message: "\(k) isn't a key.") }
                p.playKey = k.isEmpty ? nil : k
                Store.shared.update(p)
                return Outcome(text: "Saved.", summary: k.isEmpty ? "\(p.name) plays in its chart's key" : "\(p.name) plays in \(k)")
            case "attach_chord_chart":
                let p = try presentation(input["presentation"])
                let given = (input["path"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let url: URL
                if given.isEmpty {
                    guard let found = ChordCharts.find(for: p) else {
                        return Outcome(text: "No chord chart for \(p.name) in ProPresenter's libraries or the Chord Charts folder. Export a ChordPro chart from MultiTracks or SongSelect, or import the song from ProPresenter with its chords.", isError: true)
                    }
                    url = found
                } else {
                    url = URL(fileURLWithPath: (given as NSString).expandingTildeInPath)
                }
                let r = try ChordCharts.attach(url, to: p)
                let text = given.isEmpty ? r.message + " (from \(url.lastPathComponent))" : r.message
                return Outcome(text: text, summary: r.message)
            case "read_document":
                let raw = (input["path"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let text = try await DocumentText.read(raw)
                return Outcome(text: text, summary: "Read \((raw as NSString).lastPathComponent)")
            case "collect_media":
                let r = MediaCollect.run()
                return Outcome(text: json(["copied": r.copied, "presentations_updated": r.presentations, "added_to_media_bin": r.addedToBin, "missing": r.missing]),
                               summary: "Collected \(r.copied.count) media files" + (r.missing.isEmpty ? "" : ", \(r.missing.count) missing"))
            case "import_library":
                let path = (input["path"] as? String).map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? ProPresenterPlaylists.activeWorkspace
                guard FileManager.default.fileExists(atPath: path.path) else { throw ToolError(message: "Nothing at \(path.path).") }
                // A whole workspace: its libraries, then its playlists.
                let workspace = ProPresenterPlaylists.isWorkspace(path)
                let r = await Importer.run([workspace ? path.appendingPathComponent("Libraries") : path])
                let playlists = workspace ? await ProPresenterPlaylists.importPlaylists(workspace: path) : []
                var out: [String: Any] = ["added": r.added, "skipped_already_in_library": r.skipped, "failed": r.failed]
                if workspace { out["workspace"] = path.lastPathComponent; out["playlists"] = playlists }
                return Outcome(text: json(out),
                               summary: "Imported \(r.added.count), skipped \(r.skipped.count)" + (r.failed.isEmpty ? "" : ", \(r.failed.count) failed")
                                   + (playlists.isEmpty ? "" : "; \(playlists.count) playlist\(playlists.count == 1 ? "" : "s")"))
            default:
                return Outcome(text: "No tool named \(name).", isError: true)
            }
        } catch {
            return Outcome(text: error.localizedDescription, isError: true)
        }
    }

    struct ToolError: LocalizedError {
        var message: String
        var errorDescription: String? { message }
    }

    // MARK: Lookups

    static func presentation(_ v: Any?) throws -> Presentation {
        let s = (v as? String ?? "").trimmingCharacters(in: .whitespaces)
        let store = Store.shared
        if let id = UUID(uuidString: s), let p = store.presentation(id) { return p }
        if let p = store.presentations.first(where: { $0.name.caseInsensitiveCompare(s) == .orderedSame }) { return p }
        if let p = store.presentations.first(where: { $0.name.lowercased().hasPrefix(s.lowercased()) && !s.isEmpty }) { return p }
        throw ToolError(message: "No presentation called \(s). Use get_show for the list.")
    }

    static func playlist(_ v: Any?) throws -> Playlist {
        let s = (v as? String ?? "").trimmingCharacters(in: .whitespaces)
        let all = Store.shared.show.playlists
        if let id = UUID(uuidString: s), let p = all.first(where: { $0.id == id }) { return p }
        if let p = all.first(where: { $0.name.caseInsensitiveCompare(s) == .orderedSame }) { return p }
        throw ToolError(message: "No playlist called \(s).")
    }

    static func theme(_ v: Any?) -> Theme? {
        guard let s = v as? String, !s.isEmpty else { return nil }
        let all = Store.shared.show.themes
        if let id = UUID(uuidString: s) { return all.first { $0.id == id } }
        return all.first { $0.name.caseInsensitiveCompare(s) == .orderedSame }
    }

    static func defaultTheme(for kind: PresentationKind) -> Theme {
        let store = Store.shared
        if let t = store.typeTheme(kind) { return t }
        switch kind {
        case .song, .scripture: return store.theme(Defaults.lyricsThemeID) ?? store.defaultTheme
        case .message, .announcement: return store.theme(Defaults.messageThemeID) ?? store.defaultTheme
        case .other: return store.defaultTheme
        }
    }

    static func mediaRef(_ path: String) throws -> MediaRef {
        if let m = Store.shared.show.media.first(where: { $0.path == path || $0.name == path }) { return m }
        if path.lowercased().hasPrefix("ndi") {
            let want = path.dropFirst(3).trimmingCharacters(in: CharacterSet(charactersIn: ": ")).lowercased()
            var all = NDIFeed.shared.sources()
            if all.isEmpty { Thread.sleep(forTimeInterval: 1.5); all = NDIFeed.shared.sources() }
            guard let n = all.first(where: { want.isEmpty || $0.lowercased().contains(want) }) else {
                throw ToolError(message: all.isEmpty ? (NDIFeed.runtime == nil ? "NDI isn't installed on this Mac. The free NDI runtime is at ndi.video (it comes with the NDI SDK for Apple)." : "No NDI sources on the network yet.")
                                : "No NDI source called \(want). There are: \(all.joined(separator: ", ")).")
            }
            return NDIFeed.ref(for: n)
        }
        if path.lowercased().hasPrefix("window") {
            // window <app> [title]: an app's window from the media bin, or that app's largest window
            let want = path.dropFirst(6).trimmingCharacters(in: CharacterSet(charactersIn: ": ")).lowercased()
            if let m = Store.shared.show.media.first(where: { $0.kind == .window && (want.isEmpty || $0.name.lowercased().contains(want)) }) { return m }
            guard !want.isEmpty else { throw ToolError(message: "Say which app: window Zoom.") }
            return WindowFeed.ref(bundleID: "", app: want, title: "")
        }
        if path.lowercased().hasPrefix("camera") {
            let want = path.dropFirst(6).trimmingCharacters(in: CharacterSet(charactersIn: ": ")).lowercased()
            let all = CameraFeed.devices()
            guard let d = all.first(where: { want.isEmpty || $0.localizedName.lowercased().contains(want) || $0.uniqueID == want }) else {
                throw ToolError(message: all.isEmpty ? "No cameras or capture devices on this Mac." : "No camera called \(want). There are: \(all.map(\.localizedName).joined(separator: ", ")).")
            }
            return CameraFeed.ref(for: d)
        }
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.fileExists(atPath: path), let m = MediaRef.from(url: url) else {
            throw ToolError(message: "No media file at \(path).")
        }
        Store.shared.editShow { $0.media.append(m) }
        return m
    }

    static func day(_ s: String) -> Date? {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; return f.date(from: s)
    }

    // MARK: Building

    /// The connector's groups, matched to the presentation's own by name and position. A slide that was there keeps
    /// everything the operator did to it (element ids, word formatting, box style, builds, media, actions); only
    /// its words change, and word formatting follows them by a diff, as Edit as text does.
    static func groups(_ v: Any?, keeping old: [SlideGroup]) -> [SlideGroup] {
        let list = v as? [[String: Any]] ?? []
        var used = Set<UUID>()
        let newNames = Set(list.map { $0["name"] as? String ?? "Group" })
        return list.enumerated().map { gi, g in
            let name = g["name"] as? String ?? "Group"
            let given = (g["id"] as? String).flatMap(UUID.init(uuidString:)).flatMap { id in old.first { $0.id == id && !used.contains(id) } }
            let sameSpot = old.indices.contains(gi) && old[gi].name == name && !used.contains(old[gi].id) ? old[gi] : nil
            // Renamed where it stands: the group in this spot, whose old name is gone from the list.
            let renamed = old.indices.contains(gi) && !used.contains(old[gi].id) && !newNames.contains(old[gi].name) ? old[gi] : nil
            let prior = given ?? sameSpot ?? old.first { $0.name == name && !used.contains($0.id) } ?? renamed
            if let prior { used.insert(prior.id) }
            // A slide is {"text": ...}; a plain string is taken as its text (it used to drop without a word).
            let slideInput = (g["slides"] as? [Any] ?? []).compactMap { v -> [String: Any]? in
                if let d = v as? [String: Any] { return d }
                if let t = v as? String { return ["text": t] }
                return nil
            }
            let slides = slideInput.enumerated().map { i, s -> Slide in
                let words = s["text"] as? String ?? ""
                guard let prior, prior.slides.indices.contains(i) else {
                    var slide = Slide.text(words, label: s["label"] as? String ?? "")
                    slide.notes = s["notes"] as? String ?? ""
                    if let a = s["auto_advance_seconds"] as? Double { slide.autoAdvance = a }
                    return slide
                }
                var slide = prior.slides[i]
                if let t = slide.elements.firstIndex(where: { $0.kind == .text }) {
                    if slide.elements[t].text != words {
                        if words.isEmpty, slide.elements[t].box == .safe, slide.elements[t].style == nil {
                            slide.elements.remove(at: t)
                        } else {
                            if let sp = slide.elements[t].spans {
                                slide.elements[t].spans = RichText.reconcile(RichText.fit(sp, to: slide.elements[t].text), to: words)
                            }
                            slide.elements[t].text = words
                        }
                    }
                } else if !words.isEmpty {
                    slide.elements.insert(SlideElement(text: words), at: 0)
                }
                if let l = s["label"] as? String { slide.label = l }
                if let n = s["notes"] as? String { slide.notes = n }
                if let a = s["auto_advance_seconds"] as? Double { slide.autoAdvance = a }
                return slide
            }
            var group = SlideGroup(name: name, color: SlideGroup.defaultColor(for: name), slides: slides)
            if let prior {
                group.id = prior.id
                // A renamed group takes its new name's color unless the operator chose one.
                if prior.name == name || prior.color != SlideGroup.defaultColor(for: prior.name) { group.color = prior.color }
            }
            return group
        }
    }

    /// An announcement loop steps on its own: a slide with no time of its own gets 8 seconds, as New Announcement
    /// does, so a loop made by the connector never sits on one slide.
    static func timeLoop(_ p: inout Presentation) {
        guard p.kind == .announcement, p.loops else { return }
        for gi in p.groups.indices {
            for si in p.groups[gi].slides.indices where p.groups[gi].slides[si].autoAdvance == nil {
                p.groups[gi].slides[si].autoAdvance = 8
            }
        }
    }

    /// After the groups change: every arrangement keeps its order, less the groups that are gone;
    /// one left empty is deleted. Says what changed, and which new groups no arrangement plays.
    static func keepArrangements(_ p: inout Presentation, before: Presentation, placing: Bool) -> [String] {
        let ids = Set(p.groups.map(\.id))
        let oldIDs = Set(before.groups.map(\.id))
        let gone = before.groups.filter { !ids.contains($0.id) }
        var notes: [String] = []
        for i in p.arrangements.indices.reversed() {
            let kept = p.arrangements[i].groupIDs.filter(ids.contains)
            guard kept != p.arrangements[i].groupIDs else { continue }
            let lost = gone.filter { g in p.arrangements[i].groupIDs.contains(g.id) }.map(\.name)
            if kept.isEmpty {
                notes.append("Arrangement \(p.arrangements[i].name) had only removed groups and was deleted.")
                p.arrangements.remove(at: i)
            } else {
                notes.append("Arrangement \(p.arrangements[i].name) no longer plays \(lost.joined(separator: ", ")).")
                p.arrangements[i].groupIDs = kept
            }
        }
        if let a = p.arrangementID, !p.arrangements.contains(where: { $0.id == a }) { p.arrangementID = nil }
        let new = p.groups.filter { !oldIDs.contains($0.id) }.map(\.name)
        if !new.isEmpty, !placing, !p.arrangements.isEmpty {
            notes.append("New groups \(new.joined(separator: ", ")) are in no arrangement yet; send arrangement to place them in the chosen one.")
        }
        return notes
    }

    /// Playlist items that chose an arrangement this presentation no longer has play its own order.
    static func dropStalePlaylistArrangements(_ p: Presentation) -> [String] {
        let have = Set(p.arrangements.map(\.id))
        var count = 0
        for pl in Store.shared.show.playlists {
            for item in pl.items {
                if case .presentation(let id) = item.kind, id == p.id, let a = item.arrangementID, !have.contains(a) { count += 1 }
            }
        }
        guard count > 0 else { return [] }
        Store.shared.editShow { s in
            for i in s.playlists.indices {
                for j in s.playlists[i].items.indices {
                    if case .presentation(let id) = s.playlists[i].items[j].kind, id == p.id,
                       let a = s.playlists[i].items[j].arrangementID, !have.contains(a) {
                        s.playlists[i].items[j].arrangementID = nil
                    }
                }
            }
        }
        return ["\(count) playlist item\(count == 1 ? "" : "s") chose a deleted arrangement and now play\(count == 1 ? "s" : "") the song's own order."]
    }

    static func setArrangement(_ p: inout Presentation, _ names: [String]) {
        let ids = names.compactMap { n in p.groups.first { $0.name.caseInsensitiveCompare(n) == .orderedSame }?.id }
        guard !ids.isEmpty else { return }
        if let i = p.arrangements.firstIndex(where: { $0.name == "Assistant" }) {
            p.arrangements[i].groupIDs = ids
            p.arrangementID = p.arrangements[i].id
        } else {
            let a = Arrangement(name: "Assistant", groupIDs: ids)
            p.arrangements.append(a)
            p.arrangementID = a.id
        }
    }

    /// New items take the ids of old items of the same kind, in order, so the live
    /// item and the operator's place follow them (Live.playlistsChanged follows ids).
    static func keepIDs(_ new: [PlaylistItem], from old: [PlaylistItem]) -> [PlaylistItem] {
        var pool = old
        return new.map { n in
            var n = n
            if let j = pool.firstIndex(where: { $0.kind == n.kind }) {
                n.id = pool[j].id
                if n.arrangementID == nil { n.arrangementID = pool[j].arrangementID }
                pool.remove(at: j)
            }
            return n
        }
    }

    /// edit_playlist: one insert, move or remove, ids kept.
    /// Live commands the operator window has that the shared command words don't (they are not macro steps):
    /// the Outputs switch, and adding or taking time off a running timer.
    static func liveExtra(_ cmd: String) throws -> String? {
        let words = cmd.lowercased().split(separator: " ").map(String.init)
        let live = Live.shared
        if words.first == "outputs" || words.first == "screens", words.count == 2 {
            let on: Bool
            switch words[1] {
            case "on", "show": on = true
            case "off", "hide": on = false
            case "toggle": on = !live.showScreens
            default: return nil
            }
            live.showScreens = on
            OutputWindows.shared.sync()
            return on ? "Outputs on" : "Outputs off"
        }
        // timer add|subtract <minutes> [<name>]: a countdown gets more or less time left; an elapsed timer reads more or less.
        if words.first == "timer", words.count >= 3, ["add", "subtract", "remove"].contains(words[1]), let m = Double(words[2]) {
            let name = cmd.split(separator: " ").dropFirst(3).joined(separator: " ")
            let timers = Store.shared.show.timers
            guard let t = name.isEmpty ? (timers.count == 1 ? timers.first : nil)
                    : timers.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ToolError(message: name.isEmpty ? "Say which timer." : "No timer called \(name).")
            }
            if t.kind == .countdownToTime { throw ToolError(message: "\(t.name) counts to a time of day: change its target with set_object.") }
            var secs = m * 60 * (words[1] == "add" ? 1 : -1)
            if t.kind != .elapsed { secs = -secs }            // a countdown counts elapsed time down from its length
            var r = live.timers[t.id] ?? Live.TimerRun()
            r.banked += secs
            live.timers[t.id] = r
            return "\(words[1] == "add" ? "Added" : "Took") \(m.formatted()) min \(words[1] == "add" ? "to" : "off") \(t.name)"
        }
        return nil
    }

    static func editPlaylist(_ input: [String: Any]) throws -> Outcome {
        let store = Store.shared, live = Live.shared
        let pl: Playlist
        if let v = input["playlist"] { pl = try playlist(v) }
        else if let id = live.slide?.playlistID ?? UIState.shared.playlistID, let p = store.playlist(id) { pl = p }
        else { throw ToolError(message: "Say which playlist.") }
        var list = pl.items
        func name(_ it: PlaylistItem) -> String {
            switch it.kind {
            case .header(let h): return h
            case .placeholder(let n): return n
            case .presentation(let id): return it.label ?? store.presentation(id)?.name ?? ""
            case .media(let m): return m.name
            }
        }
        func find(_ ref: String) throws -> Int {
            let r = ref.trimmingCharacters(in: .whitespaces)
            if r.lowercased() == "live" {
                if let c = live.slide ?? live.announcement, c.playlistID == pl.id, let i = c.itemIndex, list.indices.contains(i) { return i }
                throw ToolError(message: "Nothing from \(pl.name) is on screen now.")
            }
            if let n = Int(r) {
                guard list.indices.contains(n - 1) else { throw ToolError(message: "\(pl.name) has \(list.count) items.") }
                return n - 1
            }
            let hits = list.indices.filter { name(list[$0]).caseInsensitiveCompare(r) == .orderedSame }
            if hits.count == 1 { return hits[0] }
            if hits.count > 1 { throw ToolError(message: "\(r) is in \(pl.name) \(hits.count) times (items \(hits.map { String($0 + 1) }.joined(separator: ", "))). Say which by number.") }
            throw ToolError(message: "No item called \(r) in \(pl.name).")
        }
        func target(count: Int) throws -> Int {
            if let a = input["after"] as? String { return try find(a) + 1 }
            if let b = input["before"] as? String { return try find(b) }
            return count
        }
        var summary = ""
        if let ins = input["insert"] as? [String: Any] {
            var it = try items([ins])[0]
            if let l = input["label"] as? String, !l.isEmpty { it.label = l }
            let at = try target(count: list.count)
            list.insert(it, at: min(at, list.count))
            summary = "Added \(name(it)) to \(pl.name) at \(min(at, list.count - 1) + 1)"
        } else if let m = input["move"] as? String {
            let from = try find(m)
            let it = list[from]
            var at = try target(count: list.count)
            list.remove(at: from)
            if at > from { at -= 1 }
            list.insert(it, at: min(at, list.count))
            summary = "Moved \(name(it)) to \(min(at, list.count - 1) + 1) in \(pl.name)"
        } else if let r = input["remove"] as? String {
            let i = try find(r)
            if let c = live.slide, c.playlistID == pl.id, c.itemIndex == i {
                throw ToolError(message: "\(name(list[i])) is on screen now. Clear it or move on first.")
            }
            summary = "Removed \(name(list[i])) from \(pl.name)"
            list.remove(at: i)
        } else { throw ToolError(message: "Give insert, move or remove.") }
        store.editShow { s in if let i = s.playlists.firstIndex(where: { $0.id == pl.id }) { s.playlists[i].items = list } }
        let names = list.enumerated().map { "\($0.offset + 1). \(name($0.element))" }
        return Outcome(text: json(["items": names]), summary: summary)
    }

    static func items(_ v: Any?) throws -> [PlaylistItem] {
        try (v as? [[String: Any]] ?? []).map { i in
            if let h = i["header"] as? String {
                return PlaylistItem(kind: .header(h), color: (i["color"] as? String).flatMap(RGBA.init(hex:)))
            }
            if let n = i["placeholder"] as? String { return PlaylistItem(kind: .placeholder(n)) }
            if let p = i["presentation"] { return PlaylistItem(kind: .presentation(try presentation(p).id)) }
            if let m = i["media"] as? String { return PlaylistItem(kind: .media(try mediaRef(m))) }
            throw ToolError(message: "Each item needs a header, placeholder, presentation or media.")
        }
    }

    static func applyMedia(_ p: inout Presentation, _ media: MediaRef?, slides: [Int]?) {
        let order = p.ordered()
        let targets = Set((slides ?? Array(1...max(1, order.count))).compactMap { n in order.indices.contains(n - 1) ? order[n - 1].slide.id : nil })
        for gi in p.groups.indices {
            for si in p.groups[gi].slides.indices where targets.contains(p.groups[gi].slides[si].id) {
                p.groups[gi].slides[si].media = media
            }
        }
    }

    static func setTheme(_ input: [String: Any]) throws -> Outcome {
        let store = Store.shared
        let name = input["name"] as? String ?? "Theme"
        var t = theme(name) ?? Theme(name: name)
        if let f = input["font"] as? String {
            guard NSFontManager.shared.availableFontFamilies.contains(where: { $0.caseInsensitiveCompare(f) == .orderedSame }) else {
                throw ToolError(message: "The font \(f) is not installed on this Mac.")
            }
            t.text.font = f
        }
        if let w = input["weight"] as? Int { t.text.weight = w }
        if let s = input["size"] as? Double { t.text.size = s }
        if let c = (input["color"] as? String).flatMap(RGBA.init(hex:)) { t.text.color = c }
        if let a = input["align"] as? String { t.text.hAlign = ["left": .leading, "right": .trailing][a] ?? .center }
        if let v = input["vertical"] as? String { t.text.vAlign = VAlign(rawValue: v) ?? .middle }
        if let u = input["uppercase"] as? Bool { t.text.uppercase = u }
        if let s = input["shadow"] as? Bool { t.text.shadow = s }
        if let o = input["outline"] as? Double { t.text.outline = o }
        if let b = (input["background"] as? String).flatMap(RGBA.init(hex:)) { t.background = b }
        if let m = input["background_media"] as? String { t.media = m.isEmpty ? nil : try mediaRef(m) }
        if let box = input["text_box"] as? [String: Any] {
            t.textBox = Box(x: box["x"] as? Double ?? t.textBox.x, y: box["y"] as? Double ?? t.textBox.y,
                            w: box["w"] as? Double ?? t.textBox.w, h: box["h"] as? Double ?? t.textBox.h)
        }
        let saved = t
        store.editShow { s in
            if let i = s.themes.firstIndex(where: { $0.id == saved.id }) { s.themes[i] = saved } else { s.themes.append(saved) }
        }
        return Outcome(text: json(["id": t.id.uuidString]), summary: "Saved theme \(t.name)")
    }

    static func generate(_ input: [String: Any]) async throws -> Outcome {
        let prompt = input["prompt"] as? String ?? ""
        let name = input["name"] as? String ?? "Graphic"
        let url = try await OpenAIImages.generate(prompt: prompt, name: name)
        guard let media = MediaRef.from(url: url) else { throw ToolError(message: "Saved an image the app cannot read.") }
        Store.shared.editShow { $0.media.append(media) }
        var note = "Added to the media bin at \(url.path)."
        if let attach = input["attach_to"] as? [String: Any] {
            if let t = attach["theme"], var th = theme(t) {
                th.media = media
                let saved = th
                Store.shared.editShow { s in if let i = s.themes.firstIndex(where: { $0.id == saved.id }) { s.themes[i] = saved } }
                note += " Set as the background of \(th.name)."
            } else if let pv = attach["presentation"] {
                var p = try presentation(pv)
                applyMedia(&p, media, slides: (attach["slide"] as? Int).map { [$0] })
                Store.shared.update(p)
                note += " Put on \(p.name)."
            }
        }
        return Outcome(text: note, summary: "Made graphic \(media.name)")
    }

    static func setScreen(_ input: [String: Any]) -> Outcome {
        let name = input["name"] as? String ?? "Screen"
        let store = Store.shared
        var s = store.show.screens.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? ScreenConfig(name: name)
        if let r = input["role"] as? String, let role = ScreenRole(rawValue: r) {
            s.role = role
            if role == .stage && s.stageLayoutID == nil { s.stageLayoutID = store.show.stageLayouts.first?.id }
        }
        if let e = input["enabled"] as? Bool { s.enabled = e }
        if let w = (input["width"] as? NSNumber)?.intValue, (16...16384).contains(w) { s.width = w }
        if let h = (input["height"] as? NSNumber)?.intValue, (16...16384).contains(h) { s.height = h }
        if let g = input["group"] as? [[String: Any]] {
            if g.isEmpty { s.output = .none } else {
                func num(_ d: [String: Any], _ k: String) -> Int? { (d[k] as? NSNumber)?.intValue }
                let mode = (g.first?["mode"] as? String) ?? "1080p5994"
                if g.allSatisfy({ num($0, "w") == nil }) {
                    s.output = .decklinkGroup(tiles: DeckLinkTile.split(width: s.width, height: s.height, devices: g.compactMap { num($0, "output") }, mode: mode))
                } else {
                    s.output = .decklinkGroup(tiles: g.compactMap { d in num(d, "output").map { DeckLinkTile(device: $0, mode: (d["mode"] as? String) ?? mode, x: num(d, "x") ?? 0, y: num(d, "y") ?? 0, w: num(d, "w") ?? s.width, h: num(d, "h") ?? s.height) } })
                }
            }
        }
        if let c = input["cuelights"] as? String { s.lightsShare = c == "words" ? "words" : c == "off" ? "off" : nil }
        if let sh = input["shape"] as? [String: Any] {
            if sh.isEmpty { s.shape = nil } else {
                var v = s.shape ?? ScreenShape()
                func n(_ k: String) -> Double? { (sh[k] as? Double) ?? (sh[k] as? Int).map(Double.init) }
                if let shows = sh["shows"] as? String {
                    let o = max(0, min(960, n("overlap") ?? 240)), w = 960 + o / 2, fade = o * 1920 / w
                    switch shows {
                    case "left": v.region = Box(x: 0, y: (1080 - w * 9 / 16) / 2, w: w, h: w * 9 / 16); v.blendRight = fade; v.blendLeft = 0
                    case "right": v.region = Box(x: 1920 - w, y: (1080 - w * 9 / 16) / 2, w: w, h: w * 9 / 16); v.blendLeft = fade; v.blendRight = 0
                    default: v.region = nil; v.blendLeft = 0; v.blendRight = 0
                    }
                }
                if let r = n("corner_radius") { v.cornerRadius = max(0, r) }
                if let m = sh["mask"] as? String { v.maskPath = m.isEmpty ? nil : (m as NSString).expandingTildeInPath }
                if let x = n("blend_left") { v.blendLeft = x }
                if let x = n("blend_right") { v.blendRight = x }
                if let x = n("blend_top") { v.blendTop = x }
                if let x = n("blend_bottom") { v.blendBottom = x }
                if let g = n("gamma") { v.gamma = g }
                s.shape = v.isPlain ? nil : v
            }
        }
        if let o = (input["output"] as? String)?.trimmingCharacters(in: .whitespaces) {
            let low = o.lowercased()
            if low == "none" { s.output = .none }
            else if low == "window" { s.output = .window }
            else if low.hasPrefix("ndi") {
                let name = o.dropFirst(3).replacingOccurrences(of: "alpha", with: "", options: .caseInsensitive).trimmingCharacters(in: .whitespaces)
                s.output = .ndi(name: name.isEmpty ? s.name : name, alpha: low.contains("alpha"))
            }
            else if low.hasPrefix("blackmagic") || low.hasPrefix("decklink") {
                // "blackmagic 0", "blackmagic 0 key" (the card's keyer), "blackmagic fill 0 key 1" (two outputs),
                // with an optional mode such as 1080p5994.
                let mode = DeckLinkOutputs.modes.first { low.contains($0) } ?? "1080p2997"
                let rest = low.replacingOccurrences(of: mode, with: " ")
                let nums = rest.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
                if low.contains("fill"), nums.count >= 2 {
                    s.output = .decklinkFillKey(fill: nums[0], key: nums[1], mode: mode)
                } else {
                    s.output = .decklink(device: nums.first ?? 0, mode: mode, keyer: low.contains("key"))
                }
            } else if let d = DisplayInfo.all().first(where: { $0.name.caseInsensitiveCompare(o) == .orderedSame || "\($0.number)" == o }) {
                s.output = d.target
            } else {
                return Outcome(text: "No display called \(o). Displays: \(OutputWindows.displayNames.joined(separator: ", ")).", isError: true)
            }
        }
        let saved = s
        store.editShow { sh in
            if let i = sh.screens.firstIndex(where: { $0.id == saved.id }) { sh.screens[i] = saved } else { sh.screens.append(saved) }
        }
        OutputWindows.shared.sync()       // don't wait for the operator window to notice
        var note = "Saved."
        if case .ndi = saved.output, let err = NDIOutputs.shared.lastError { note += " " + err }
        return Outcome(text: note, summary: "Set screen \(s.name)")
    }

    static func setCanvas(_ input: [String: Any]) throws -> Outcome {
        let store = Store.shared
        let name = (input["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw ToolError(message: "Name the canvas.") }
        func num(_ v: Any?) -> Double? { (v as? Double) ?? (v as? Int).map(Double.init) }
        let existing = store.show.canvases.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        if input["delete"] as? Bool == true {
            guard let c = existing else { throw ToolError(message: "No canvas called \(name).") }
            store.editShow { sh in
                sh.canvases.removeAll { $0.id == c.id }
                for i in sh.screens.indices where sh.screens[i].canvasID == c.id { sh.screens[i].canvasID = nil; sh.screens[i].canvasPart = nil }
            }
            Live.shared.playOnCanvas(c.id, nil)
            OutputWindows.shared.sync()
            return Outcome(text: "Removed.", summary: "Removed canvas \(c.name)")
        }
        var c = existing ?? MediaCanvas(name: name)
        if let w = num(input["width"]) { c.width = max(16, min(16384, Int(w))) }
        if let h = num(input["height"]) { c.height = max(16, min(16384, Int(h))) }
        if let sp = input["spans"] as? Bool { c.spans = sp }
        if let f = input["follows_main"] as? Bool { c.followsMain = f }
        let entries = input["screens"] as? [[String: Any]] ?? []
        var parts: [(UUID, CanvasPart?)] = []
        var missing: [String] = []
        for (i, e) in entries.enumerated() {
            let sn = e["screen"] as? String ?? ""
            guard let sc = store.show.screens.first(where: { $0.name.caseInsensitiveCompare(sn) == .orderedSame }) else { missing.append(sn); continue }
            if (e["part"] as? String)?.lowercased() == "none" { parts.append((sc.id, nil)); continue }
            var part = CanvasPart()
            if input["split"] as? Bool == true { part = .slice(i, of: entries.count) }
            if let pd = e["part"] as? [String: Any] {
                part = CanvasPart(x: max(0, min(1, num(pd["x"]) ?? 0)), y: max(0, min(1, num(pd["y"]) ?? 0)),
                                  w: max(0.001, min(1, num(pd["w"]) ?? 1)), h: max(0.001, min(1, num(pd["h"]) ?? 1)))
            }
            parts.append((sc.id, part))
        }
        if !missing.isEmpty { throw ToolError(message: "No screen called \(missing.joined(separator: ", ")). Screens: \(store.show.screens.map(\.name).joined(separator: ", ")).") }
        let saved = c
        store.editShow { sh in
            if let i = sh.canvases.firstIndex(where: { $0.id == saved.id }) { sh.canvases[i] = saved } else { sh.canvases.append(saved) }
            for (id, part) in parts {
                guard let i = sh.screens.firstIndex(where: { $0.id == id }) else { continue }
                if let part { sh.screens[i].canvasID = saved.id; sh.screens[i].canvasPart = part.isWhole ? nil : part }
                else if sh.screens[i].canvasID == saved.id { sh.screens[i].canvasID = nil; sh.screens[i].canvasPart = nil }
            }
        }
        OutputWindows.shared.sync()
        var note = "Saved."
        if let play = (input["play"] as? String)?.trimmingCharacters(in: .whitespaces), !play.isEmpty {
            if ["clear", "stop", "none"].contains(play.lowercased()) { Live.shared.perform(.canvasMedia(canvas: saved.id, media: nil)); note += " Cleared." }
            else {
                let m = try Store.shared.show.media.first { $0.name.caseInsensitiveCompare(play) == .orderedSame }
                    ?? mediaRef((play as NSString).expandingTildeInPath)
                Live.shared.perform(.canvasMedia(canvas: saved.id, media: m))
                note += " Playing \(m.name)."
            }
        }
        return Outcome(text: note, summary: "Set canvas \(saved.name) (\(saved.sizeText))")
    }

    static func setLook(_ input: [String: Any]) throws -> Outcome {
        let store = Store.shared
        let name = input["name"] as? String ?? "Look"
        var look = store.show.looks.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } ?? Look(name: name)
        for entry in input["screens"] as? [[String: Any]] ?? [] {
            let sname = entry["screen"] as? String ?? ""
            guard let screen = store.show.screens.first(where: { $0.name.caseInsensitiveCompare(sname) == .orderedSame }) else {
                throw ToolError(message: "No screen called \(sname).")
            }
            let layers = Set((entry["layers"] as? [String] ?? []).compactMap(Layer.init(rawValue:)))
            // Keeps the screen's stage layout and lower third in this look (set_look used to wipe them).
            var sl = look.screens[screen.id] ?? ScreenLook()
            sl.layers = layers
            if entry["theme"] != nil { sl.themeID = theme(entry["theme"])?.id }
            look.screens[screen.id] = sl
        }
        let saved = look
        store.editShow { s in
            if let i = s.looks.firstIndex(where: { $0.id == saved.id }) { s.looks[i] = saved } else { s.looks.append(saved) }
        }
        return Outcome(text: "Saved.", summary: "Saved look \(look.name)")
    }

    // MARK: Reading

    static func json(_ v: Any) -> String {
        guard JSONSerialization.isValidJSONObject(v),
              let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]) else { return "\(v)" }
        return String(data: d, encoding: .utf8) ?? ""
    }

    static func detail(_ p: Presentation, full: Bool = false) -> [String: Any] {
        func plain<T: Encodable>(_ v: T) -> Any { (try? JSONEncoder().encode(v)).flatMap { try? JSONSerialization.jsonObject(with: $0, options: .fragmentsAllowed) } ?? NSNull() }
        return [
            "id": p.id.uuidString, "name": p.name, "kind": p.kind.rawValue,
            "theme": Store.shared.theme(for: p).name,
            "arrangement": p.arrangements.first { $0.id == p.arrangementID }.map { a in a.groupIDs.compactMap { id in p.groups.first { $0.id == id }?.name } } ?? [],
            // The sections as written, once each: what update_presentation's groups replace.
            "groups": p.groups.map { ["id": $0.id.uuidString, "name": $0.name, "slides": $0.slides.count] as [String: Any] },
            "arrangements": p.arrangements.map { a in ["name": a.name, "chosen": a.id == p.arrangementID,
                                                       "order": a.groupIDs.compactMap { id in p.groups.first { $0.id == id }?.name }] as [String: Any] },
            "slides": p.ordered().map { ps -> [String: Any] in
                var d: [String: Any] = ["n": ps.index + 1, "group": ps.group.name, "text": ps.slide.plainText]
                if !ps.slide.label.isEmpty { d["label"] = ps.slide.label }
                if !ps.slide.notes.isEmpty { d["notes"] = ps.slide.notes }
                if let m = ps.slide.media { d["media"] = m.path }
                if !ps.slide.enabled { d["disabled"] = true }
                if full {
                    // What edit_slides needs: ids, chords, cues and the full background.
                    d["id"] = ps.slide.id.uuidString; d["group_id"] = ps.group.id.uuidString
                    if let c = ps.slide.chords { d["chords"] = c }
                    if !ps.slide.actions.isEmpty { d["actions"] = plain(ps.slide.actions) }
                    if let m = ps.slide.media { d["media"] = plain(m) }
                    let others = ps.slide.elements.filter { $0.kind != .text }.count
                    if others > 0 { d["objects"] = others }
                }
                return d
            },
        ]
    }

    static func liveState() -> [String: Any] {
        let live = Live.shared
        var d: [String: Any] = ["look": Store.shared.currentLook.name, "screens_on": live.showScreens]
        if let p = live.presentation(for: live.slide), let s = live.currentSlide {
            d["slide"] = ["presentation": p.name, "n": s.index + 1, "group": s.group.name, "text": s.slide.plainText]
        }
        if let n = live.nextSlide { d["next"] = n.slide.plainText }
        if let m = live.media { d["media"] = m.name }
        if let a = AudioDeck.shared.playing {
            d["music"] = a.name
            d["music_level_db"] = Int(max(AudioDeck.shared.levels.0, AudioDeck.shared.levels.1))
        }
        if let m = live.message { d["message"] = m.text }
        if let s = live.stageMessage { d["stage_message"] = s }
        if !live.props.isEmpty { d["props"] = Store.shared.show.props.filter { live.props.contains($0.id) }.map(\.name) }
        // Timers that are running or have run, in seconds as their readout shows them (left, or elapsed).
        let store = Store.shared
        let timers: [[String: Any]] = store.show.timers.compactMap { t in
            guard let r = live.timers[t.id], r.running || r.banked != 0 else { return nil }
            return ["name": t.name, "running": r.running, "seconds": Int(live.timerValue(t.id).rounded())]
        }
        if !timers.isEmpty { d["timers"] = timers }
        let stages: [String: String] = Dictionary(uniqueKeysWithValues: store.show.screens.filter { $0.role == .stage }.compactMap { sc in
            store.stageLayout(store.stageLayoutID(for: sc)).map { (sc.name, $0.name) }
        })
        if !stages.isEmpty { d["stage_layouts"] = stages }
        return d
    }

    /// get_show: a short summary by default; one section in full on request.
    static func showView(_ input: [String: Any]) throws -> [String: Any] {
        let section = (input["section"] as? String ?? "summary").lowercased()
        let q = (input["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        func matches(_ n: String) -> Bool { q.isEmpty || n.localizedCaseInsensitiveContains(q) }
        let full = showSummary()
        let store = Store.shared
        switch section {
        case "all": return full
        case "presentations":
            return ["presentations": (full["presentations"] as? [[String: Any]] ?? []).filter { matches($0["name"] as? String ?? "") }]
        case "playlists": return ["playlists": full["playlists"] ?? [], "current_playlist": full["current_playlist"] ?? ""]
        case "screens":
            var d: [String: Any] = [:]
            for k in ["screens", "canvases", "displays", "blackmagic_devices", "blackmagic", "ndi"] { d[k] = full[k] }
            return d
        case "media":
            return ["media_bin": (full["media_bin"] as? [[String: String]] ?? []).filter { matches($0["name"] ?? "") }]
        case "activity": return ["activity": full["activity"] ?? []]
        case "summary": break
        default: throw ToolError(message: "section is one of summary, presentations, playlists, screens, media, activity, all.")
        }
        let s = store.show
        var d: [String: Any] = ["today": full["today"] ?? "", "live": full["live"] ?? [:]]
        let current = store.currentPlaylist
        if let pl = current, let all = full["playlists"] as? [[String: Any]], let mine = all.first(where: { ($0["id"] as? String) == pl.id.uuidString }) {
            d["current_playlist"] = mine
            let ids = pl.items.compactMap { i -> UUID? in if case .presentation(let id) = i.kind { return id } else { return nil } }
            d["presentations_in_it"] = ids.compactMap { store.presentation($0) }.map { ["id": $0.id.uuidString, "name": $0.name, "kind": $0.kind.rawValue] }
        }
        d["other_playlists"] = store.numberedPlaylists.filter { $0.id != current?.id }.prefix(12).map { ["id": $0.id.uuidString, "name": $0.name] }
        d["counts"] = ["presentations": store.presentations.count, "playlists": s.playlists.count, "media_bin": s.media.count,
                       "missing_media": MediaCheck.missing().count]
        d["themes"] = s.themes.map(\.name)
        d["looks"] = s.looks.map(\.name)
        d["screens"] = s.screens.map { ["name": $0.name, "role": $0.role.rawValue, "enabled": $0.enabled] as [String: Any] }
        d["macros"] = s.macros.map(\.name)
        d["timers"] = s.timers.map(\.name)
        d["messages"] = s.messages.map(\.name)
        d["props"] = s.props.map(\.name)
        d["more"] = "get_show section: presentations, playlists, screens, media, activity or all; search_library finds songs by words"
        return d
    }

    static func showSummary() -> [String: Any] {
        let store = Store.shared
        let s = store.show
        func name(_ id: UUID) -> String { store.presentation(id)?.name ?? "missing" }
        return [
            "today": ISO8601DateFormatter().string(from: Date()).prefix(10).description,
            "presentations": store.presentations.map { p in
                ["id": p.id.uuidString, "name": p.name, "kind": p.kind.rawValue, "slides": p.ordered().count,
                 "groups": p.groups.map(\.name), "theme": store.theme(for: p).name] as [String: Any]
            },
            "playlists": s.playlists.map { pl in
                ["id": pl.id.uuidString, "name": pl.name,
                 "items": pl.items.map { i -> String in
                     switch i.kind {
                     case .header(let h): return "# \(h)" + (i.color.map { " (\($0.hexString))" } ?? "")
                     case .placeholder(let n): return "placeholder: \(n)"
                     case .presentation(let id): return i.label.map { $0 + " (slides: \(name(id)))" } ?? name(id)
                     case .media(let m): return "media: \(m.name)"
                     }
                 }] as [String: Any]
            },
            "themes": s.themes.map { ["name": $0.name, "font": $0.text.font, "size": $0.text.size] as [String: Any] },
            "looks": s.looks.map(\.name),
            "screens": s.screens.map { sc -> [String: Any] in
                var out = "none"
                switch sc.output {
                case .none: out = "none"
                case .window: out = "window"
                case .display(let d): out = DisplayInfo.name(of: d)
                case .decklink(let d, let m, let k): out = "blackmagic \(d) \(m)" + (k ? " key" : "")
                case .decklinkFillKey(let f, let k, let m): out = "blackmagic fill \(f) key \(k) \(m)"
                case .decklinkGroup(let t): out = "blackmagic group " + t.map { "\($0.device):\($0.x),\($0.y),\($0.w),\($0.h) \($0.mode)" }.joined(separator: " ")
                case .ndi(let n, let a): out = "ndi \(n)" + (a ? " alpha" : "")
                }
                var d: [String: Any] = ["name": sc.name, "role": sc.role.rawValue, "output": out, "enabled": sc.enabled]
                if let c = Store.shared.canvas(sc.canvasID) {
                    let p = sc.canvasPart ?? CanvasPart()
                    d["canvas"] = c.name; d["part"] = ["x": p.x, "y": p.y, "w": p.w, "h": p.h]
                }
                // This screen's own fades, which win over the show's, presentation's and slide's.
                if let t = sc.slideTransition { d["words_transition"] = t.summary }
                if let t = sc.mediaTransition { d["media_transition"] = t.summary }
                return d
            },
            "activity": Array(Live.shared.activity.suffix(30)),
            "current_playlist": store.currentPlaylist?.name ?? "",
            "canvases": s.canvases.map { c -> [String: Any] in
                ["name": c.name, "width": c.width, "height": c.height, "follows_main": c.followsMain, "spans": c.spans,
                 "playing": Live.shared.media(onCanvas: c)?.name ?? ""] as [String: Any]
            },
            "displays": DisplayInfo.all().map { "\($0.number): \($0.name) \(Int($0.pixels.width))x\(Int($0.pixels.height))" + ($0.id == OutputWindows.operatorDisplay?.id ? " (operator)" : "") },
            "blackmagic_devices": DeckLinkOutputs.shared.devices.map { d -> [String: Any] in
                ["number": d.index, "name": d.name, "keyer": d.supportsKeying, "keying_profile": d.keyingProfile ?? ""] as [String: Any]
            },
            "blackmagic": ["built_in": DeckLinkOutputs.shared.builtWithSDK, "driver": DeckLinkOutputs.shared.available,
                           "running": Array(DeckLinkOutputs.shared.running.values), "error": DeckLinkOutputs.shared.lastError ?? ""] as [String: Any],
            "ndi": ["runtime": NDIFeed.runtime ?? "not installed", "sending": Array(NDIOutputs.shared.running.values),
                    "error": NDIOutputs.shared.lastError ?? "", "sources_seen": NDIFeed.shared.sources()] as [String: Any],
            "macros": s.macros.map(\.name),
            "timers": s.timers.map(\.name),
            "messages": s.messages.map { ["name": $0.name, "template": $0.template] },
            "props": s.props.map(\.name),
            "media_bin": s.media.map { ["name": $0.name, "path": $0.path, "kind": $0.kind.rawValue] },
            "live": liveState(),
        ]
    }
}

/// Things the assistant saves by name (macros, messages, timers).
protocol NamedByID { var id: UUID { get set }; var name: String { get } }
extension Macro: NamedByID {}
extension MessageDef: NamedByID {}
extension TimerDef: NamedByID {}

extension AssistantTools {
    /// Saves `item` in place of the one with its name, keeping that one's id and place in the list,
    /// so whatever refers to it by id (slide actions, mappings, collections, stage items) still does.
    /// Other copies with the same name go; a new name is added at the end.
    static func replaceByName<T: NamedByID>(_ list: inout [T], _ item: T) {
        var item = item
        guard let i = list.firstIndex(where: { $0.name == item.name }) else { list.append(item); return }
        item.id = list[i].id
        list[i] = item
        list.removeAll { $0.name == item.name && $0.id != item.id }
    }
}
