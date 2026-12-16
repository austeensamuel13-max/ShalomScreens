import Foundation

/// Quick, targeted edits to a presentation, so a connector changes one slide, one section or one cue
/// without sending the whole presentation back, which keeps the connector quick.
/// Slides are named by their number in play order (as get_presentation lists them) or their id; sections
/// by id, or by name with "#2" for the second section of that name as written.
@MainActor
enum SongTools {
    typealias Outcome = AssistantTools.Outcome
    typealias ToolError = AssistantTools.ToolError

    nonisolated static let names = ["edit_slides", "set_group_slides", "add_group", "set_section_media"]
    static func handles(_ name: String) -> Bool { names.contains(name) }

    nonisolated(unsafe) static let definitions: [[String: Any]] = {
        func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String]) -> [String: Any] {
            ["name": name, "description": description, "input_schema": ["type": "object", "properties": props, "required": required]]
        }
        let str: [String: Any] = ["type": "string"]
        let pres: [String: Any] = ["type": "string", "description": "Presentation id or name"]
        let groupRef: [String: Any] = ["type": "string", "description": "Section id, or its name (\"Chorus\"; \"Chorus#2\" for the second Chorus as written)"]
        let slideFields: [String: Any] = [
            "text": ["type": "string", "description": "The words, \\n between lines"],
            "chords": ["type": "string", "description": "The words with [chord] marks, for the stage; \"\" removes"],
            "notes": str, "label": str,
        ]
        let newSlide: [String: Any] = ["type": "object", "properties": slideFields, "required": ["text"]]
        return [
            tool("edit_slides", """
                Change single slides in place, everything else untouched. Each edit names a slide by its number \
                in play order (get_presentation) or its id, and sets any of: text (the first text box's words), \
                chords, notes, label, enabled, media (a file path for the slide's background, or "" to remove), \
                actions (the full list, as get_presentation with detail shows them), add_actions, \
                remove_actions (action kinds to drop, e.g. ["canvasMedia"]). delete: true removes the slide; \
                insert_after: true adds a new slide after it with the given fields (styled like it, no cues). \
                Numbers refer to the presentation before this call.
                """,
                 ["presentation": pres, "edits": ["type": "array", "items": ["type": "object", "properties": slideFields.merging([
                    "slide": ["description": "Number in play order, or slide id"],
                    "enabled": ["type": "boolean"], "media": str,
                    "actions": ["type": "array", "items": ["type": "object"]],
                    "add_actions": ["type": "array", "items": ["type": "object"]],
                    "remove_actions": ["type": "array", "items": str],
                    "delete": ["type": "boolean"], "insert_after": ["type": "boolean"],
                 ]) { a, _ in a }, "required": ["slide"]]]],
                 ["presentation", "edits"]),
            tool("set_group_slides", """
                Rewrite one section's slides (to re-break lyrics, say two lines a slide). Slide 1 keeps the \
                section's first slide (its cues, background and style); later slides reuse the old ones in \
                order, and extra slides copy the last one's style without cues. Every place the section is \
                sung follows. Give chords per slide to keep the band's chart lined up.
                """,
                 ["presentation": pres, "group": groupRef, "slides": ["type": "array", "items": newSlide]],
                 ["presentation", "group", "slides"]),
            tool("add_group", """
                Add a section and put it in every arrangement: position start, end, before:<section> or \
                after:<section>. slides may be [{"text": ""}] for a blank slide. copy_cues_from takes the first \
                slide's cues, background and stage layout from another section (an intro that brings the look \
                up before Verse 1).
                """,
                 ["presentation": pres, "name": str, "position": str,
                  "slides": ["type": "array", "items": newSlide], "copy_cues_from": groupRef],
                 ["presentation", "name", "position"]),
            tool("set_section_media", """
                Set the background of each section, on its first slide: on a canvas (the LED wall, by canvas \
                name or id) or, with no canvas, the slide's own background (the media layer). plan lists \
                {group, media} with media a file path, or {group, variant} with variant a letter from pack, a \
                folder of looks named "… – A.mp4", "… – B.mp4" (Sunday Screens), so a song builds A to C. \
                clear_others (default true) removes that canvas's cues from every other slide first.
                """,
                 ["presentation": pres, "canvas": str,
                  "pack": ["type": "string", "description": "Folder holding the look's variations"],
                  "plan": ["type": "array", "items": ["type": "object", "properties": [
                    "group": groupRef, "media": str, "variant": str], "required": ["group"]]],
                  "clear_others": ["type": "boolean"]],
                 ["presentation", "plan"]),
        ]
    }()

    static func run(_ name: String, _ input: [String: Any]) throws -> Outcome {
        var p = try AssistantTools.presentation(input["presentation"])
        let summary: String
        switch name {
        case "edit_slides": summary = try editSlides(&p, input["edits"] as? [[String: Any]] ?? [])
        case "set_group_slides": summary = try setGroupSlides(&p, input)
        case "add_group": summary = try addGroup(&p, input)
        case "set_section_media": summary = try sectionMedia(&p, input)
        default: throw ToolError(message: "Unknown tool \(name)")
        }
        Store.shared.update(p)
        let saved = Store.shared.presentation(p.id) ?? p
        return Outcome(text: AssistantTools.json(AssistantTools.detail(saved, full: true)), summary: summary)
    }

    // MARK: Finding

    /// A section by id, or by name ("Chorus#2": the second one as written).
    static func groupIndex(_ p: Presentation, _ ref: Any?) throws -> Int {
        let r = (ref as? String ?? "").trimmingCharacters(in: .whitespaces)
        if let u = UUID(uuidString: r), let i = p.groups.firstIndex(where: { $0.id == u }) { return i }
        var name = r, n = 1
        if let hash = r.lastIndex(of: "#"), let k = Int(r[r.index(after: hash)...]) { name = String(r[..<hash]); n = k }
        let hits = p.groups.indices.filter { p.groups[$0].name.caseInsensitiveCompare(name.trimmingCharacters(in: .whitespaces)) == .orderedSame }
        guard n >= 1, n <= hits.count else {
            throw ToolError(message: "No section \(r). Sections: " + p.groups.map(\.name).joined(separator: ", "))
        }
        return hits[n - 1]
    }

    /// A slide by play-order number or id, as (group, slide) indices in `groups`.
    static func slideIndex(_ p: Presentation, _ ref: Any?) throws -> (Int, Int) {
        if let s = ref as? String, let u = UUID(uuidString: s) {
            for (gi, g) in p.groups.enumerated() { if let si = g.slides.firstIndex(where: { $0.id == u }) { return (gi, si) } }
            throw ToolError(message: "No slide \(s)")
        }
        let n = (ref as? Int) ?? (ref as? NSNumber)?.intValue ?? Int(ref as? String ?? "") ?? 0
        let order = p.ordered()
        guard n >= 1, n <= order.count else { throw ToolError(message: "Slide \(n) is out of range (1 to \(order.count))") }
        let ps = order[n - 1]
        guard let gi = p.groups.firstIndex(where: { $0.id == ps.group.id }) else { throw ToolError(message: "Slide \(n) not found") }
        return (gi, ps.slideIndex)
    }

    // MARK: Slide fields

    static func setText(_ s: inout Slide, _ text: String) {
        if let i = s.elements.firstIndex(where: { $0.kind == .text }) {
            s.elements[i].text = text
            s.elements[i].spans = nil
        } else if !text.isEmpty {
            s.elements.append(SlideElement(text: text))
        }
    }

    static func apply(_ e: [String: Any], to s: inout Slide) throws {
        if let t = e["text"] as? String { setText(&s, t) }
        if let c = e["chords"] as? String { s.chords = c.isEmpty ? nil : c }
        if let n = e["notes"] as? String { s.notes = n }
        if let l = e["label"] as? String { s.label = l }
        if let b = e["enabled"] as? Bool { s.enabled = b }
        if let m = e["media"] as? String {
            if m.isEmpty { s.media = nil }
            else {
                guard var ref = MediaRef.from(url: URL(fileURLWithPath: m)) else { throw ToolError(message: "Not a picture or video: \(m)") }
                ref.loop = true
                s.media = ref
            }
        }
        if let kinds = e["remove_actions"] as? [String] {
            s.actions.removeAll { a in kinds.contains(where: { k in actionKind(a) == k }) }
        }
        if let list = e["actions"] { s.actions = try decodeActions(list) }
        if let list = e["add_actions"] { s.actions += try decodeActions(list) }
    }

    static func decodeActions(_ v: Any) throws -> [Action] {
        guard JSONSerialization.isValidJSONObject(v) else { throw ToolError(message: "actions must be a list of objects") }
        let data = try JSONSerialization.data(withJSONObject: v)
        do { return try JSONDecoder().decode([Action].self, from: data) }
        catch { throw ToolError(message: "Those actions don't read: \(error.localizedDescription). Copy the shape get_presentation (detail) shows.") }
    }

    static func actionKind(_ a: Action) -> String {
        guard let d = try? JSONEncoder().encode(a), let o = try? JSONSerialization.jsonObject(with: d) else { return "" }
        if let dict = o as? [String: Any] { return dict.keys.first ?? "" }
        return o as? String ?? ""
    }

    /// A new slide styled like `like`: its text box style, none of its cues or background.
    static func fresh(like: Slide?) -> Slide {
        var s = Slide()
        if let t = like?.elements.first(where: { $0.kind == .text }) {
            var e = t
            e.id = UUID(); e.text = ""; e.spans = nil
            s.elements = [e]
        }
        return s
    }

    // MARK: Tools

    static func editSlides(_ p: inout Presentation, _ edits: [[String: Any]]) throws -> String {
        // Resolve every slide first, so numbers mean the presentation as it was.
        let targets = try edits.map { (try slideIndex(p, $0["slide"]), $0) }
        let ids = targets.map { p.groups[$0.0.0].slides[$0.0.1].id }
        var changed = 0, added = 0, removed = 0
        for (k, (_, e)) in targets.enumerated() {
            guard let gi = p.groups.firstIndex(where: { $0.slides.contains { $0.id == ids[k] } }),
                  let si = p.groups[gi].slides.firstIndex(where: { $0.id == ids[k] }) else { continue }
            if e["delete"] as? Bool == true { p.groups[gi].slides.remove(at: si); removed += 1; continue }
            if e["insert_after"] as? Bool == true {
                var s = fresh(like: p.groups[gi].slides[si])
                var f = e; f.removeValue(forKey: "insert_after")
                try apply(f, to: &s)
                p.groups[gi].slides.insert(s, at: si + 1); added += 1
                continue
            }
            try apply(e, to: &p.groups[gi].slides[si]); changed += 1
        }
        return [changed > 0 ? "changed \(changed)" : nil, added > 0 ? "added \(added)" : nil, removed > 0 ? "removed \(removed)" : nil]
            .compactMap { $0 }.joined(separator: ", ").capitalizedFirst + " slide" + (changed + added + removed == 1 ? "" : "s") + " in \(p.name)"
    }

    static func setGroupSlides(_ p: inout Presentation, _ input: [String: Any]) throws -> String {
        let gi = try groupIndex(p, input["group"])
        let specs = input["slides"] as? [[String: Any]] ?? []
        guard !specs.isEmpty else { throw ToolError(message: "Give at least one slide") }
        let old = p.groups[gi].slides
        var out: [Slide] = []
        for (i, spec) in specs.enumerated() {
            var s = i < old.count ? old[i] : fresh(like: out.last ?? old.last)
            setText(&s, spec["text"] as? String ?? "")
            // Chords follow the words: given ones, else none (old chords would no longer line up).
            s.chords = (spec["chords"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            if let n = spec["notes"] as? String { s.notes = n }
            if let l = spec["label"] as? String { s.label = l }
            out.append(s)
        }
        // A cue on a slide that goes away moves to the last slide kept, so nothing the section fired is lost.
        for s in old.dropFirst(out.count) where !s.actions.isEmpty { out[out.count - 1].actions += s.actions }
        p.groups[gi].slides = out
        return "\(p.groups[gi].name) in \(p.name): \(old.count) to \(out.count) slides"
    }

    static func addGroup(_ p: inout Presentation, _ input: [String: Any]) throws -> String {
        let name = input["name"] as? String ?? "Intro"
        var g = SlideGroup(name: name, color: SlideGroup.defaultColor(for: name))
        let specs = input["slides"] as? [[String: Any]] ?? [["text": ""]]
        for spec in specs {
            var s = fresh(like: p.groups.first?.slides.first)
            try apply(spec, to: &s)
            g.slides.append(s)
        }
        if g.slides.isEmpty { g.slides = [Slide()] }
        if let from = input["copy_cues_from"] {
            let src = p.groups[try groupIndex(p, from)].slides.first
            g.slides[0].actions = src?.actions ?? []
            g.slides[0].media = src?.media
        }
        let pos = (input["position"] as? String ?? "end").trimmingCharacters(in: .whitespaces)
        let lower = pos.lowercased()
        var anchor: UUID? = nil, after = true
        if lower.hasPrefix("after:") || lower.hasPrefix("before:") {
            after = lower.hasPrefix("after:")
            anchor = p.groups[try groupIndex(p, String(pos.drop(while: { $0 != ":" }).dropFirst()))].id
        }
        // As written.
        if lower == "start" { p.groups.insert(g, at: 0) }
        else if let anchor, let i = p.groups.firstIndex(where: { $0.id == anchor }) { p.groups.insert(g, at: after ? i + 1 : i) }
        else { p.groups.append(g) }
        // Every arrangement.
        for ai in p.arrangements.indices {
            var ids = p.arrangements[ai].groupIDs
            if lower == "start" { ids.insert(g.id, at: 0) }
            else if let anchor, let i = ids.firstIndex(of: anchor) { ids.insert(g.id, at: after ? i + 1 : i) }
            else { ids.append(g.id) }
            p.arrangements[ai].groupIDs = ids
        }
        return "Added \(name) to \(p.name)"
    }

    static func sectionMedia(_ p: inout Presentation, _ input: [String: Any]) throws -> String {
        let store = Store.shared
        var canvas: MediaCanvas? = nil
        if let c = input["canvas"] as? String, !c.isEmpty {
            canvas = store.show.canvases.first { $0.id.uuidString == c || $0.name.caseInsensitiveCompare(c) == .orderedSame }
                ?? store.show.canvases.first { $0.name.lowercased().contains(c.lowercased()) }
            guard canvas != nil else { throw ToolError(message: "No canvas \(c). Canvases: " + store.show.canvases.map(\.name).joined(separator: ", ")) }
        }
        let pack = input["pack"] as? String
        var refs: [String: MediaRef] = [:]        // one id per file, as the app's own cues share them
        func media(_ item: [String: Any]) throws -> MediaRef {
            var path = item["media"] as? String ?? ""
            if path.isEmpty, let v = item["variant"] as? String, let pack {
                let files = (try? FileManager.default.contentsOfDirectory(atPath: pack)) ?? []
                guard let f = files.sorted().first(where: { n in
                    let base = (n as NSString).deletingPathExtension
                    return base.hasSuffix("– \(v)") || base.hasSuffix("- \(v)") || base.hasSuffix(" \(v)")
                }) else { throw ToolError(message: "No variation \(v) in \(pack)") }
                path = (pack as NSString).appendingPathComponent(f)
            }
            if let r = refs[path] { return r }
            guard var r = MediaRef.from(url: URL(fileURLWithPath: path)) else { throw ToolError(message: "Not a picture or video: \(path)") }
            r.loop = true
            if canvas != nil { r.muted = true }
            refs[path] = r
            return r
        }
        let plan = input["plan"] as? [[String: Any]] ?? []
        let resolved = try plan.map { (try groupIndex(p, $0["group"]), try media($0)) }
        if let canvas, input["clear_others"] as? Bool ?? true {
            for gi in p.groups.indices {
                for si in p.groups[gi].slides.indices {
                    p.groups[gi].slides[si].actions.removeAll { if case .canvasMedia(let c, _) = $0 { return c == canvas.id }; return false }
                }
            }
        }
        for (gi, m) in resolved {
            guard !p.groups[gi].slides.isEmpty else { continue }
            if let canvas {
                p.groups[gi].slides[0].actions.removeAll { if case .canvasMedia(let c, _) = $0 { return c == canvas.id }; return false }
                p.groups[gi].slides[0].actions.insert(.canvasMedia(canvas: canvas.id, media: m), at: 0)
            } else {
                p.groups[gi].slides[0].media = m
            }
        }
        return "Set \(resolved.count) section backgrounds in \(p.name)" + (canvas.map { " on \($0.name)" } ?? "")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
