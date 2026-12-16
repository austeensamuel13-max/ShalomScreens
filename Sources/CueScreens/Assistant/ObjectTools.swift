import Foundation

/// Read, write and delete any stored thing in the library as JSON, so Claude can program and change
/// all of it. The friendly tools stay for everyday work; these reach everything else, including
/// what a person sets in the UI that no friendly tool covers: stage layouts, props, lower thirds, macros
/// with MIDI, OSC and network sends, mappings, audio playlists, every theme field, slide elements, the show
/// profile and the logo. Changes go through the same Store paths as the UI, so what is live follows by id
/// and each change is one Edit > Undo step (and the undo tool).
@MainActor
enum ObjectTools {
    /// The kinds in show.json, by the name the tools use and the key it is stored under.
    nonisolated static let collections: [(kind: String, key: String, what: String)] = [
        ("playlist", "playlists", "service orders"),
        ("theme", "themes", "text styles for slides: font, size, colour, box, background, effects"),
        ("look", "looks", "what each screen shows: its layers, theme, stage layout and lower third"),
        ("screen", "screens", "outputs (the friendly set_screen covers outputs and masks)"),
        ("stage_layout", "stageLayouts", "stage display designs: where current, next, notes, clock, timers, messages and chords sit. Each item: kind, box {x,y,w,h on 1920x1080}, size, color, showChords, numbers, timerID, screenID, and optional style (left out = built-in default): font (family), weight (100-900), hAlign (leading|center|trailing), vAlign (top|middle|bottom), uppercase, chordColor, chordScale (chords against the words, 0.7), fill (box behind), cornerRadius, borderColor, borderWidth, padding (8), labelColor (timer name, playback times), showLabel (timer name), overrunColor (timer past zero), accentColor (playback next section), prefix (text before, e.g. next group \"Next: \"), showKey (key beside the group name), clockFormat (e.g. h:mm, HH:mm:ss)"),
        ("prop", "props", "overlays: logos, bugs, full screen props"),
        ("lower_third", "lowerThirds", "lower third designs for the stream or side screens"),
        ("message", "messages", "audience and stage messages, with {fields}"),
        ("timer", "timers", "countdowns, countdowns to a time, elapsed timers"),
        ("macro", "macros", "buttons that run actions, including MIDI, OSC, TCP, UDP, RossTalk and HTTP sends"),
        ("mapping", "mappings", "MIDI, OSC and network triggers that run actions"),
        ("audio_playlist", "audioPlaylists", "walk-in music and other music playlists"),
        ("canvas", "canvases", "media surfaces across screens"),
        ("macro_collection", "macroCollections", "groups of macros"),
        ("prop_collection", "propCollections", "groups of props"),
        ("media", "media", "the media bin: files the app plays"),
        ("media_collection", "mediaCollections", "groups of media bin items (ids from media)"),
        ("media_folder", "mediaFolders", "folders on this Mac shown in the media and audio browser: path and name"),
        ("playlist_folder", "playlistFolders", "folders in the playlist bin: name and playlist ids in order"),
    ]
    /// Single settings in show.json.
    nonisolated static let settings: [(key: String, what: String)] = [
        ("control", "MIDI, network control, Churchfront Tracks sync, guide track (the remote password is never shown or set here)"),
        ("logo", "the media shown by Clear to logo"),
        ("slideTransition", "the show's text transition"),
        ("mediaTransition", "the show's media transition"),
        ("typeThemes", "each presentation kind's default theme id"),
        ("showProfile", "what Show mode leaves open, locks or hides"),
        ("actionColors", "the colour of each kind of slide action's chip on the slide thumbnails, as {value: {kind: {r, g, b, a}}} (0 to 1); kinds: " + ActionCategory.allCases.map { "\($0.rawValue) (\($0.title.lowercased()))" }.joined(separator: ", ") + "; a kind left out takes its default"),
        ("mix", "the audio mix (not in the show file): {value: {music, video, main (0 to 1), musicMuted, videoMuted, mainMuted}}"),
        ("softLoops", "video files that loop with a 2 s soft crossfade from their end into their start, as {value: [file paths]}; the copies are made in the background, one at a time"),
        ("serviceTimes", "when the church meets, as {value: [{weekday 1 Sunday to 7, hour, minute}]}: a timer of kind toNextService counts to the next one"),
    ]
    nonisolated static let names = ["get_object", "set_object", "delete_object", "undo"]
    static func handles(_ name: String) -> Bool { names.contains(name) }

    nonisolated(unsafe) static let definitions: [[String: Any]] = {
        func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String] = []) -> [String: Any] {
            ["name": name, "description": description, "input_schema": ["type": "object", "properties": props, "required": required]]
        }
        let kinds = ["presentation"] + collections.map(\.kind) + ["setting"]
        let str: [String: Any] = ["type": "string"]
        let kind: [String: Any] = ["type": "string", "enum": kinds]
        return [
            tool("get_object", "Read anything in the library exactly as it is stored, as JSON. Without id: that kind's list (id and name) and what its fields mean. With id: the whole thing, every field. Read before set_object, and use it as the shape for new ones. Kinds: " + kinds.joined(separator: ", ") + ". Settings (kind setting, id its key): " + settings.map(\.key).joined(separator: ", ") + ".",
                                ["kind": kind, "id": ["type": "string", "description": "Id or exact name (for setting: its key)"]], ["kind"]),
            tool("set_object", "Change or add anything in the library as JSON, live and safe during a service (what is on screen follows by id). With an existing id or name, the fields given are merged into it (objects merge, lists and values replace); replace true writes the whole object instead. Without one, it is added (an id is made; missing fields take defaults). Keep ids you read: slides, groups, elements and items are followed by id. Dictionaries keyed by id (a look's screens) are stored as a list of id, value, id, value. Returns the saved object.",
                                ["kind": kind, "id": ["type": "string", "description": "Id or exact name of the one to change; omit to add"],
                                 "object": ["type": "object", "description": "The fields to set"],
                                 "replace": ["type": "boolean", "description": "Write the whole object instead of merging"],
                                 "position": ["type": "integer", "description": "Move it to this place in its list, 1 based (screens: the order of the Outputs previews and screen pickers; looks, stage layouts, macros, timers and the rest likewise). object can be {} to only move it."]], ["kind", "object"]),
            tool("delete_object", "Delete one thing. Presentations go to the Trash and are taken out of playlists. Something on screen now is refused.",
                                ["kind": ["type": "string", "enum": ["presentation"] + collections.map(\.kind)], "id": str], ["kind", "id"]),
            tool("undo", "Undo the last change to the library (yours or the operator's), as Edit > Undo does. What is live on the screens is never changed by undo.", [:]),
        ]
    }()

    static func run(_ name: String, _ input: [String: Any], confirm: (String) async -> Bool) async throws -> AssistantTools.Outcome {
        let kind = input["kind"] as? String ?? ""
        let ref = (input["id"] as? String)?.trimmingCharacters(in: .whitespaces)
        switch name {
        case "undo":
            guard let what = Store.shared.nextUndoName else { return .init(text: "Nothing to undo.") }
            Store.shared.undo()
            return .init(text: "Undone.", summary: what.isEmpty ? "Undid the last change" : "Undid \(what)")
        case "get_object": return try get(kind, ref)
        case "set_object":
            guard let obj = input["object"] as? [String: Any] else { throw AssistantTools.ToolError(message: "Give object.") }
            return try set(kind, ref, obj, replace: input["replace"] as? Bool ?? false, position: (input["position"] as? Int) ?? (input["position"] as? Double).map(Int.init))
        case "delete_object":
            guard let ref else { throw AssistantTools.ToolError(message: "Give id.") }
            return try await delete(kind, ref, confirm: confirm)
        default: throw AssistantTools.ToolError(message: "Unknown tool \(name).")
        }
    }

    // MARK: JSON

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()
    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
    static func dict<T: Encodable>(_ v: T) throws -> Any { try JSONSerialization.jsonObject(with: encoder.encode(v), options: [.fragmentsAllowed]) }
    static func decode<T: Decodable>(_ t: T.Type, _ v: Any) throws -> T {
        try decoder.decode(t, from: JSONSerialization.data(withJSONObject: v, options: [.fragmentsAllowed]))
    }
    static func text(_ v: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: v, options: [.sortedKeys, .fragmentsAllowed]) else { return "\(v)" }
        return String(data: d, encoding: .utf8) ?? ""
    }

    /// Objects merge key by key; anything else (lists, values) is replaced.
    static func merge(_ base: Any, _ patch: Any) -> Any {
        guard var b = base as? [String: Any], let p = patch as? [String: Any] else { return patch }
        for (k, v) in p { b[k] = b[k].map { merge($0, v) } ?? v }
        return b
    }

    static func label(_ o: [String: Any]) -> String {
        (o["name"] as? String) ?? (o["title"] as? String) ?? (o["path"] as? String).map { ($0 as NSString).lastPathComponent } ?? ""
    }

    static func find(_ list: [[String: Any]], _ ref: String, kind: String) throws -> Int {
        if let i = list.firstIndex(where: { ($0["id"] as? String)?.caseInsensitiveCompare(ref) == .orderedSame }) { return i }
        let hits = list.indices.filter { label(list[$0]).caseInsensitiveCompare(ref) == .orderedSame }
        if hits.count == 1 { return hits[0] }
        if hits.count > 1 { throw AssistantTools.ToolError(message: "\(hits.count) \(kind)s are called \(ref). Use the id (get_object lists them).") }
        throw AssistantTools.ToolError(message: "No \(kind) called \(ref).")
    }

    /// Control settings only the operator changes, in Setup: the remote password (never read or written here) and who
    /// may control the app from another computer, and the password-less presentation API port (read here, never
    /// written), and the Director address typed by hand (a computer the app trusts to drive the slides).
    /// A prompt-injected document must not be able to open the app to the network.
    static let operatorOnlyControlKeys = ["remotePassword", "allowRemoteControl", "allowedHosts", "proPresenterAPIEnabled", "proPresenterAPIPort", "directorAddress"]

    /// The remote password stays out of everything the connector reads or writes.
    static func redact(_ key: String, _ v: Any) -> Any {
        guard key == "control", var c = v as? [String: Any] else { return v }
        c.removeValue(forKey: "remotePassword")
        return c
    }

    static func collectionKey(_ kind: String) throws -> String {
        guard let c = collections.first(where: { $0.kind == kind }) else {
            throw AssistantTools.ToolError(message: "Unknown kind \(kind). Kinds: presentation, \(collections.map(\.kind).joined(separator: ", ")), setting.")
        }
        return c.key
    }

    // MARK: Read

    static func get(_ kind: String, _ ref: String?) throws -> AssistantTools.Outcome {
        let store = Store.shared
        if kind == "presentation" {
            guard let ref, !ref.isEmpty else {
                return .init(text: text(store.presentations.map { ["id": $0.id.uuidString, "name": $0.name, "kind": $0.kind.rawValue] }))
            }
            let p = try AssistantTools.presentation(ref)
            return .init(text: text(try dict(p)))
        }
        let show = try dict(store.show) as? [String: Any] ?? [:]
        if kind == "setting" {
            guard let ref, !ref.isEmpty else {
                return .init(text: text(settings.map { ["key": $0.key, "what": $0.what] }))
            }
            guard settings.contains(where: { $0.key == ref }) else { throw AssistantTools.ToolError(message: "Settings: \(settings.map(\.key).joined(separator: ", ")).") }
            if ref == "mix" { return .init(text: text(mix())) }
            return .init(text: text(redact(ref, show[ref] ?? NSNull())))
        }
        let key = try collectionKey(kind)
        let list = show[key] as? [[String: Any]] ?? []
        guard let ref, !ref.isEmpty else {
            // What the kind's fields mean comes with its list, not in every chat's tool list.
            let about = collections.first { $0.kind == kind }?.what ?? ""
            return .init(text: text(["about": about, "items": list.map { ["id": $0["id"] ?? "", "name": label($0)] }]))
        }
        return .init(text: text(list[try find(list, ref, kind: kind)]))
    }

    private static func mix() -> [String: Any] {
        let d = AudioDeck.shared
        return ["music": d.volume, "video": d.videoVolume, "main": d.master,
                "musicMuted": d.musicMuted, "videoMuted": d.videoMuted, "mainMuted": d.mainMuted]
    }

    // MARK: Write

    static func set(_ kind: String, _ ref: String?, _ obj: [String: Any], replace: Bool, position: Int? = nil) throws -> AssistantTools.Outcome {
        let store = Store.shared
        if kind == "presentation" {
            var json: Any = obj
            var existing: Presentation? = nil
            if let ref, !ref.isEmpty {
                existing = try AssistantTools.presentation(ref)
                if !replace { json = merge(try dict(existing!), obj) }
            }
            var d = json as? [String: Any] ?? [:]
            if let existing { d["id"] = existing.id.uuidString } else if d["id"] == nil { d["id"] = UUID().uuidString }
            let p = try decode(Presentation.self, d)
            try verify(obj, try dict(p) as? [String: Any] ?? [:])
            if existing == nil, store.presentation(p.id) != nil { throw AssistantTools.ToolError(message: "A presentation with that id exists; give it as id to change it.") }
            store.update(p)
            return .init(text: text(try dict(store.presentation(p.id) ?? p)), summary: (existing == nil ? "Added " : "Changed ") + p.name)
        }
        var show = try dict(store.show) as? [String: Any] ?? [:]
        if kind == "setting" {
            guard let ref, settings.contains(where: { $0.key == ref }) else { throw AssistantTools.ToolError(message: "Settings: \(settings.map(\.key).joined(separator: ", ")).") }
            var patch: Any = obj["value"] ?? obj
            if ref == "mix" {
                // The mixer lives in the app's own preferences, not show.json.
                let d = AudioDeck.shared, m = patch as? [String: Any] ?? [:]
                func level(_ k: String) -> Float? { (m[k] as? NSNumber).map { max(0, min(1, $0.floatValue)) } }
                if let v = level("music") { d.volume = v }
                if let v = level("video") { d.videoVolume = v }
                if let v = level("main") { d.master = v }
                if let b = m["musicMuted"] as? Bool { d.musicMuted = b }
                if let b = m["videoMuted"] as? Bool { d.videoMuted = b }
                if let b = m["mainMuted"] as? Bool { d.mainMuted = b }
                return .init(text: text(mix()), summary: "Changed the mix")
            }
            if ref == "control", var c = patch as? [String: Any] { for k in operatorOnlyControlKeys { c.removeValue(forKey: k) }; patch = c }
            show[ref] = replace || !(show[ref] is [String: Any]) ? patch : merge(show[ref]!, patch)
            if ref == "control", var c = show[ref] as? [String: Any] {          // never touched from here
                c["remotePassword"] = store.show.control.remotePassword
                c["allowRemoteControl"] = store.show.control.allowRemoteControl
                c["allowedHosts"] = store.show.control.allowedHosts
                c["proPresenterAPIEnabled"] = store.show.control.proPresenterAPIEnabled
                c["proPresenterAPIPort"] = store.show.control.proPresenterAPIPort
                c["directorAddress"] = store.show.control.directorAddress
                show[ref] = c
            }
            try commit(show, check: nil)
            // Control changes made here take effect now, as an edit in Settings does (ports, MIDI, the guide
            // track and the vocal follower were only restarted by the Settings screens).
            if ref == "control" { ControlServices.shared.settingsChanged() }
            return .init(text: text(redact(ref, (try dict(store.show) as? [String: Any])?[ref] ?? NSNull())), summary: "Changed \(ref)")
        }
        let key = try collectionKey(kind)
        var list = show[key] as? [[String: Any]] ?? []
        var id: String
        var added = false
        if let ref, !ref.isEmpty {
            let i = try find(list, ref, kind: kind)
            id = list[i]["id"] as? String ?? ""
            var next = replace ? obj : (merge(list[i], obj) as? [String: Any] ?? obj)
            next["id"] = id
            list[i] = next
        } else {
            var next = obj
            id = (next["id"] as? String).flatMap { UUID(uuidString: $0) == nil ? nil : $0 } ?? UUID().uuidString
            if list.contains(where: { ($0["id"] as? String) == id }) { throw AssistantTools.ToolError(message: "A \(kind) with that id exists; give it as id to change it.") }
            next["id"] = id
            list.append(next)
            added = true
        }
        // A place in the list, 1 based.
        if let position, let at = list.firstIndex(where: { ($0["id"] as? String) == id }) {
            let item = list.remove(at: at)
            list.insert(item, at: max(0, min(position - 1, list.count)))
        }
        show[key] = list
        try commit(show, check: (key, id), patch: obj)
        let saved = ((try dict(store.show) as? [String: Any])?[key] as? [[String: Any]] ?? []).first { ($0["id"] as? String) == id } ?? [:]
        return .init(text: text(saved), summary: (added ? "Added \(kind) " : "Changed \(kind) ") + label(saved))
    }

    /// Decodes the edited show and saves it the way the UI does. The decoders are lenient (a bad entry is
    /// left out), so a change that would drop anything is refused instead of saved.
    static func commit(_ show: [String: Any], check: (key: String, id: String)?, patch: [String: Any]? = nil) throws {
        let store = Store.shared
        let new: ShowConfig
        do { new = try decode(ShowConfig.self, show) } catch { throw AssistantTools.ToolError(message: "That doesn't fit: \(describe(error))") }
        let after = try dict(new) as? [String: Any] ?? [:]
        let before = try dict(store.show) as? [String: Any] ?? [:]
        for c in collections {
            let want = (show[c.key] as? [Any])?.count ?? 0
            let got = (after[c.key] as? [Any])?.count ?? 0
            if got != want {
                let why = check.map { $0.key == c.key } == true ? "the \(c.kind) doesn't fit the stored shape (read one with get_object for the shape)" : "it would drop \(want - got) \(c.kind)(s)"
                throw AssistantTools.ToolError(message: "Not saved: \(why).")
            }
            _ = before
        }
        if let check {
            guard let saved = (after[check.key] as? [[String: Any]] ?? []).first(where: { ($0["id"] as? String) == check.id }) else {
                throw AssistantTools.ToolError(message: "Not saved: it doesn't fit the stored shape.")
            }
            if let patch { try verify(patch, saved) }
        }
        store.editShow { s in
            var n = new
            n.lookID = s.lookID                       // what is live is the live tool's job
            n.directorLinks = s.directorLinks
            n.control.remotePassword = s.control.remotePassword
            n.control.allowRemoteControl = s.control.allowRemoteControl
            n.control.allowedHosts = s.control.allowedHosts
            n.control.proPresenterAPIEnabled = s.control.proPresenterAPIEnabled
            n.control.proPresenterAPIPort = s.control.proPresenterAPIPort
            n.control.directorAddress = s.control.directorAddress
            s = n
        }
    }

    /// The lenient decoders skip a field they don't know and default one of the wrong type, which would
    /// save a change that quietly did nothing. Every field given must come back as given.
    static func verify(_ patch: [String: Any], _ saved: [String: Any], at path: String = "") throws {
        var unknown: [String] = [], wrong: [String] = []
        for (k, v) in patch where k != "id" {
            let here = path.isEmpty ? k : path + "." + k
            guard let s = saved[k] else { if !(v is NSNull) { unknown.append(here) }; continue }
            if let pv = v as? [String: Any] {
                guard let sv = s as? [String: Any] else { wrong.append(here); continue }
                do { try verify(pv, sv, at: here) } catch let e as AssistantTools.ToolError { throw e }
            } else if let pa = v as? [Any] {
                guard let sa = s as? [Any], sa.count == pa.count else { wrong.append(here); continue }
            } else if !same(v, s) { wrong.append(here) }
        }
        if !unknown.isEmpty {
            throw AssistantTools.ToolError(message: "Not saved: unknown field \(unknown.joined(separator: ", ")). Fields here: \(saved.keys.sorted().joined(separator: ", ")).")
        }
        if !wrong.isEmpty {
            throw AssistantTools.ToolError(message: "Not saved: \(wrong.joined(separator: ", ")) didn't take (wrong type or value). Read one with get_object for the shape.")
        }
    }
    static func same(_ a: Any, _ b: Any) -> Bool {
        if let x = a as? NSNumber, let y = b as? NSNumber { return abs(x.doubleValue - y.doubleValue) < 1e-9 || x == y }
        if let x = a as? String, let y = b as? String {
            if x == y { return true }
            if let dx = ISO8601DateFormatter().date(from: x), let dy = ISO8601DateFormatter().date(from: y) { return abs(dx.timeIntervalSince(dy)) < 1 }
            return x.caseInsensitiveCompare(y) == .orderedSame && UUID(uuidString: x) != nil
        }
        return (a as? NSObject)?.isEqual(b) ?? false
    }

    static func describe(_ e: Error) -> String {
        switch e {
        case DecodingError.keyNotFound(let k, let c): return "\(path(c.codingPath + [k])) is missing"
        case DecodingError.typeMismatch(_, let c), DecodingError.valueNotFound(_, let c): return "\(path(c.codingPath)): \(c.debugDescription)"
        case DecodingError.dataCorrupted(let c): return "\(path(c.codingPath)): \(c.debugDescription)"
        default: return e.localizedDescription
        }
    }
    static func path(_ p: [CodingKey]) -> String { p.map { $0.intValue.map { "[\($0)]" } ?? $0.stringValue }.joined(separator: ".") }

    // MARK: Delete

    static func delete(_ kind: String, _ ref: String, confirm: (String) async -> Bool) async throws -> AssistantTools.Outcome {
        let store = Store.shared, live = Live.shared
        if kind == "presentation" {
            let p = try AssistantTools.presentation(ref)
            if live.slide?.presentationID == p.id || live.announcement?.presentationID == p.id {
                throw AssistantTools.ToolError(message: "\(p.name) is on screen now. Clear it first.")
            }
            store.delete(p.id)
            return .init(text: "Moved to the Trash.", summary: "Deleted \(p.name)")
        }
        let key = try collectionKey(kind)
        var show = try dict(store.show) as? [String: Any] ?? [:]
        var list = show[key] as? [[String: Any]] ?? []
        let i = try find(list, ref, kind: kind)
        let id = list[i]["id"] as? String ?? ""
        let name = label(list[i])
        if kind == "look", UUID(uuidString: id) == store.show.lookID { throw AssistantTools.ToolError(message: "\(name) is the live look. Switch looks first.") }
        if kind == "playlist", let u = UUID(uuidString: id), live.slide?.playlistID == u || live.announcement?.playlistID == u {
            throw AssistantTools.ToolError(message: "\(name) is on screen now.")
        }
        list.remove(at: i)
        show[key] = list
        try commit(show, check: nil)
        return .init(text: "Deleted.", summary: "Deleted \(kind) \(name)")
    }
}
