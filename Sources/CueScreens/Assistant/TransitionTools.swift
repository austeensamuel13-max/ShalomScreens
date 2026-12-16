import Foundation

/// The assistant's tools for transitions, editing media and
/// placing pictures and videos on slides.
@MainActor
enum TransitionTools {
    typealias Outcome = AssistantTools.Outcome
    typealias ToolError = AssistantTools.ToolError

    nonisolated(unsafe) static let definitions: [[String: Any]] = {
        func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String] = []) -> [String: Any] {
            ["name": name, "description": description, "eager_input_streaming": true,
             "input_schema": ["type": "object", "properties": props, "required": required]]
        }
        let str: [String: Any] = ["type": "string"]
        let num: [String: Any] = ["type": "number"]
        let bool: [String: Any] = ["type": "boolean"]
        let slide: [String: Any] = ["type": "integer", "description": "1 based, in play order"]
        return [
            tool("set_transition", """
                How a layer changes: the slide layer (the words) and the media layer (backgrounds, \
                video) each have their own. Kinds: cut, dissolve (an even crossfade, the usual choice), \
                dip (through black), push, cover (the new one slides over), wipe, zoom. Push, cover and \
                wipe take a direction (left, right, up, down). Set it for the whole show, or give a \
                presentation (and a slide) to set theirs; clear removes their own so they follow the level above. \
                Give a screen (its name) to set that output's own fades, such as a slower media fade on the \
                LED wall than on the side screens: a screen's own fade wins over the show's, the presentation's \
                and the slide's. clear with a screen puts it back to following them.
                """,
                 ["layer": ["type": "string", "enum": ["slide", "media", "both"]],
                  "kind": ["type": "string", "enum": Transition.Kind.allCases.map(\.rawValue)],
                  "duration": ["type": "number", "description": "Seconds, 0.1 to 3"],
                  "direction": ["type": "string", "enum": Transition.Direction.allCases.map(\.rawValue)],
                  "presentation": str, "slide": slide,
                  "screen": ["type": "string", "description": "A screen's name, for that output's own fades"],
                  "clear": ["type": "boolean", "description": "Remove the screen's, presentation's or slide's own transition"]],
                 ["layer"]),
            tool("adjust_media", """
                Change how a picture or video is shown: scaling (fill, fit, stretch), zoom (1 is the \
                fitted size), offset_x and offset_y in canvas points (1920 by 1080; right and down are \
                positive), flips, brightness (-1 to 1, 0 is unchanged), contrast and saturation (1 is \
                unchanged, saturation 0 is black and white), blur (points), and for video in and out \
                (seconds), speed, volume (0 to 1), muted, and at_end (loop, hold, clear). Target media \
                in the bin by name, the media a slide fires (presentation and slide), or a picture or \
                video placed on a slide (presentation, slide and placed, 1 based). reset puts it back as it was.
                """,
                 ["media": ["type": "string", "description": "A media bin item's name"],
                  "presentation": str, "slide": slide,
                  "placed": ["type": "integer", "description": "Which placed picture or video on the slide, 1 based"],
                  "scaling": ["type": "string", "enum": MediaAdjust.Scaling.allCases.map(\.rawValue)],
                  "zoom": num, "offset_x": num, "offset_y": num, "flip_h": bool, "flip_v": bool,
                  "brightness": num, "contrast": num, "saturation": num, "blur": num,
                  "in": num, "out": num, "speed": num, "volume": num, "muted": bool,
                  "at_end": ["type": "string", "enum": MediaAdjust.End.allCases.map(\.rawValue)],
                  "reset": bool]),
            tool("place_media", """
                Put a picture or video on a slide itself, in a box, rather than behind it on the media \
                layer: a video playing inside a frame, a logo in a corner, a photo beside the words. \
                media is a file path or media bin name. box is in canvas points (1920 by 1080, from the \
                top left); full_screen fills the slide; without either it is centred at its own shape. \
                Placed videos are muted and loop unless adjusted with adjust_media.
                """,
                 ["presentation": str, "slide": slide, "media": str,
                  "box": ["type": "object", "properties": ["x": num, "y": num, "w": num, "h": num]],
                  "full_screen": bool],
                 ["presentation", "slide", "media"]),
            tool("slide_actions", """
                What a slide does when it goes live, besides showing: start or stop a timer, run a macro, \
                show an overlay or message, change look, play music, clear a layer, send a stage message, \
                and anything else the live tool understands. add takes commands in the live tool's words \
                ("start timer Countdown", "macro Walk In", "clear media"); remove takes 1 based positions, \
                or "all". The operator can also drag any of these onto a slide.
                """,
                 ["presentation": str, "slide": slide,
                  "add": ["type": "array", "items": str],
                  "remove": ["type": "array", "items": str]],
                 ["presentation", "slide"]),
        ]
    }()

    static func handles(_ name: String) -> Bool { ["set_transition", "adjust_media", "place_media", "slide_actions"].contains(name) }

    static func run(_ name: String, _ input: [String: Any]) throws -> Outcome {
        switch name {
        case "set_transition": return try setTransition(input)
        case "adjust_media": return try adjust(input)
        case "slide_actions": return try slideActions(input)
        default: return try place(input)
        }
    }

    /// The group and slide index (in `groups`) of a 1 based play-order slide.
    static func locate(_ p: Presentation, _ n: Any?) throws -> (Int, Int) {
        guard let n = n as? Int else { throw ToolError(message: "Give the slide number, 1 based.") }
        let o = p.ordered()
        guard o.indices.contains(n - 1) else { throw ToolError(message: "\(p.name) has \(o.count) slides.") }
        let ps = o[n - 1]
        guard let gi = p.groups.firstIndex(where: { $0.id == ps.group.id }) else { throw ToolError(message: "That slide's group is missing.") }
        return (gi, ps.slideIndex)
    }

    // MARK: set_transition

    static func setTransition(_ input: [String: Any]) throws -> Outcome {
        let layer = input["layer"] as? String ?? "both"
        let clear = input["clear"] as? Bool ?? false
        func build(_ base: Transition) -> Transition {
            var t = base
            if let k = (input["kind"] as? String).flatMap(Transition.Kind.init(rawValue:)) { t.kind = k }
            if let d = input["duration"] as? Double { t.duration = max(0.1, min(3, d)) } else if let d = input["duration"] as? Int { t.duration = max(0.1, min(3, Double(d))) }
            if let d = (input["direction"] as? String).flatMap(Transition.Direction.init(rawValue:)) { t.direction = d }
            return t
        }
        let store = Store.shared
        let slides = layer == "slide" || layer == "both", media = layer == "media" || layer == "both"
        if let name = input["screen"] as? String {
            let key = name.lowercased().trimmingCharacters(in: .whitespaces)
            guard let i = store.show.screens.firstIndex(where: { $0.name.lowercased() == key || $0.id.uuidString.lowercased() == key })
                    ?? store.show.screens.firstIndex(where: { $0.name.lowercased().contains(key) }) else {
                throw ToolError(message: "No screen called \(name). Screens: \(store.show.screens.map(\.name).joined(separator: ", ")).")
            }
            store.editShow { show in
                var sc = show.screens[i]
                if slides { sc.slideTransition = clear ? nil : build(sc.slideTransition ?? show.slideTransition) }
                if media { sc.mediaTransition = clear ? nil : build(sc.mediaTransition ?? show.mediaTransition) }
                show.screens[i] = sc
            }
            let sc = store.show.screens[i]
            return Outcome(text: "\(sc.name): words \(sc.slideTransition?.summary ?? "follow the show (\(store.show.slideTransition.summary))"), media \(sc.mediaTransition?.summary ?? "follow the show (\(store.show.mediaTransition.summary))").",
                           summary: "Set \(sc.name)'s transitions")
        }
        if let pv = input["presentation"] {
            var p = try AssistantTools.presentation(pv)
            if input["slide"] != nil {
                let (gi, si) = try locate(p, input["slide"])
                var s = p.groups[gi].slides[si]
                if slides { s.transition = clear ? nil : build(s.transition ?? p.slideTransition ?? store.show.slideTransition) }
                if media { s.mediaTransition = clear ? nil : build(s.mediaTransition ?? p.mediaTransition ?? store.show.mediaTransition) }
                p.groups[gi].slides[si] = s
                store.update(p)
                return Outcome(text: "Slide \(input["slide"] ?? "") of \(p.name): words \((s.transition ?? p.slideTransition ?? store.show.slideTransition).summary), media \((s.mediaTransition ?? p.mediaTransition ?? store.show.mediaTransition).summary).",
                               summary: "Set a slide's transition")
            }
            if slides { p.slideTransition = clear ? nil : build(p.slideTransition ?? store.show.slideTransition) }
            if media { p.mediaTransition = clear ? nil : build(p.mediaTransition ?? store.show.mediaTransition) }
            store.update(p)
            return Outcome(text: "\(p.name): words \((p.slideTransition ?? store.show.slideTransition).summary), media \((p.mediaTransition ?? store.show.mediaTransition).summary).",
                           summary: "Set \(p.name)'s transitions")
        }
        store.editShow { s in
            if slides { s.slideTransition = build(s.slideTransition) }
            if media { s.mediaTransition = build(s.mediaTransition) }
        }
        return Outcome(text: "The show: words \(store.show.slideTransition.summary), media \(store.show.mediaTransition.summary).",
                       summary: "Set the show's transitions")
    }

    // MARK: adjust_media

    static func adjust(_ input: [String: Any]) throws -> Outcome {
        func apply(_ m: inout MediaRef) {
            if input["reset"] as? Bool == true { m.adjust = nil; return }
            var a = m.adjust ?? MediaAdjust()
            func d(_ k: String) -> Double? { (input[k] as? Double) ?? (input[k] as? Int).map(Double.init) }
            if let v = (input["scaling"] as? String).flatMap(MediaAdjust.Scaling.init(rawValue:)) { a.scaling = v }
            if let v = d("zoom") { a.zoom = max(0.05, v) }
            if let v = d("offset_x") { a.offsetX = v }
            if let v = d("offset_y") { a.offsetY = v }
            if let v = input["flip_h"] as? Bool { a.flipH = v }
            if let v = input["flip_v"] as? Bool { a.flipV = v }
            if let v = d("brightness") { a.brightness = max(-1, min(1, v)) }
            if let v = d("contrast") { a.contrast = max(0, min(4, v)) }
            if let v = d("saturation") { a.saturation = max(0, min(4, v)) }
            if let v = d("blur") { a.blur = max(0, min(200, v)) }
            if let v = d("in") { a.inPoint = max(0, v) }
            if let v = d("out") { a.outPoint = v > a.inPoint ? v : nil }
            if let v = d("speed") { a.speed = max(0.1, min(4, v)) }
            if let v = d("volume") { a.volume = max(0, min(1, v)) }
            if let v = (input["at_end"] as? String).flatMap(MediaAdjust.End.init(rawValue:)) { a.end = v; m.loop = v == .loop }
            if let v = input["muted"] as? Bool { m.muted = v }
            m.adjust = a.isPlain ? nil : a
        }
        let store = Store.shared
        if let name = input["media"] as? String, input["presentation"] == nil {
            guard let i = store.show.media.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame || $0.path == name }) else {
                throw ToolError(message: "No media called \(name) in the bin.")
            }
            var m = store.show.media[i]
            apply(&m)
            store.editShow { $0.media[i] = m }
            return Outcome(text: "\(m.name): \(describe(m)).", summary: "Adjusted \(m.name)")
        }
        guard let pv = input["presentation"] else { throw ToolError(message: "Give a media bin name, or a presentation and slide.") }
        var p = try AssistantTools.presentation(pv)
        let (gi, si) = try locate(p, input["slide"])
        var s = p.groups[gi].slides[si]
        var result: MediaRef
        if let n = input["placed"] as? Int {
            let placed = s.elements.indices.filter { s.elements[$0].kind == .media }
            guard placed.indices.contains(n - 1), var m = s.elements[placed[n - 1]].media else {
                throw ToolError(message: "That slide has \(placed.count) placed pictures or videos.")
            }
            apply(&m)
            s.elements[placed[n - 1]].media = m
            result = m
        } else {
            guard var m = s.media else { throw ToolError(message: "That slide fires no media. Use placed for a picture or video on the slide.") }
            apply(&m)
            s.media = m
            result = m
        }
        p.groups[gi].slides[si] = s
        store.update(p)
        return Outcome(text: "\(result.name) on slide \(input["slide"] ?? "") of \(p.name): \(describe(result)).", summary: "Adjusted \(result.name)")
    }

    static func describe(_ m: MediaRef) -> String {
        guard let a = m.adjust else { return "as it is" + (m.muted ? ", muted" : "") }
        var parts: [String] = []
        if a.scaling != .fill { parts.append(a.scaling.title.lowercased()) }
        if abs(a.zoom - 1) > 0.001 { parts.append(String(format: "zoom %.2f", a.zoom)) }
        if abs(a.offsetX) > 0.5 || abs(a.offsetY) > 0.5 { parts.append("moved \(Int(a.offsetX)), \(Int(a.offsetY))") }
        if a.flipH { parts.append("flipped across") }
        if a.flipV { parts.append("flipped upside down") }
        if abs(a.brightness) > 0.001 { parts.append(String(format: "brightness %+.2f", a.brightness)) }
        if abs(a.contrast - 1) > 0.001 { parts.append(String(format: "contrast %.2f", a.contrast)) }
        if abs(a.saturation - 1) > 0.001 { parts.append(String(format: "saturation %.2f", a.saturation)) }
        if a.blur > 0.05 { parts.append(String(format: "blur %.0f", a.blur)) }
        if a.inPoint > 0.01 || a.outPoint != nil { parts.append(String(format: "plays %.1f to ", a.inPoint) + (a.outPoint.map { String(format: "%.1f s", $0) } ?? "the end")) }
        if abs(a.speed - 1) > 0.001 { parts.append(String(format: "speed %.2f", a.speed)) }
        if abs(a.volume - 1) > 0.001 { parts.append(String(format: "volume %.0f%%", a.volume * 100)) }
        if m.muted { parts.append("muted") }
        if m.kind == .video { parts.append("at the end: " + m.endBehavior.title.lowercased()) }
        return parts.isEmpty ? "as it is" : parts.joined(separator: ", ")
    }

    // MARK: slide_actions

    static func slideActions(_ input: [String: Any]) throws -> Outcome {
        var p = try AssistantTools.presentation(input["presentation"])
        let (gi, si) = try locate(p, input["slide"])
        var s = p.groups[gi].slides[si]
        if let rm = input["remove"] as? [String] {
            if rm.contains(where: { $0.lowercased() == "all" }) { s.actions = [] }
            else {
                let idx = Set(rm.compactMap { Int($0) }.map { $0 - 1 })
                s.actions = s.actions.enumerated().filter { !idx.contains($0.offset) }.map(\.element)
            }
        }
        var unknown: [String] = []
        for c in input["add"] as? [String] ?? [] {
            let t = c.trimmingCharacters(in: .whitespaces)
            if t.lowercased().hasPrefix("wait "), let w = Double(t.dropFirst(5).trimmingCharacters(in: .whitespaces)) { s.actions.append(.wait(w)); continue }
            let a = CommandParser.parse(t)
            if a.isEmpty { unknown.append(t) } else { for x in a where !s.actions.contains(x) { s.actions.append(x) } }
        }
        p.groups[gi].slides[si] = s
        Store.shared.update(p)
        var text = "Slide \(input["slide"] ?? "") of \(p.name) " + (s.actions.isEmpty ? "fires nothing." : "fires: " + s.actions.map(\.named).joined(separator: ", ") + ".")
        if !unknown.isEmpty { text += " Not understood: " + unknown.joined(separator: ", ") + "." }
        return Outcome(text: text, isError: !unknown.isEmpty && (input["add"] as? [String])?.count == unknown.count, summary: "Set slide actions")
    }

    // MARK: place_media

    static func place(_ input: [String: Any]) throws -> Outcome {
        var p = try AssistantTools.presentation(input["presentation"])
        let (gi, si) = try locate(p, input["slide"])
        var m = try AssistantTools.mediaRef(input["media"] as? String ?? "")
        guard m.kind == .image || m.kind == .video else { throw ToolError(message: "Only pictures and videos can be placed on a slide.") }
        m.id = UUID()
        var e = PlacedMedia.element(for: m)
        if input["full_screen"] as? Bool == true { e.box = Box(x: 0, y: 0, w: canvasSize.width, h: canvasSize.height) }
        if let b = input["box"] as? [String: Any] {
            func d(_ k: String) -> Double? { (b[k] as? Double) ?? (b[k] as? Int).map(Double.init) }
            e.box = Box(x: d("x") ?? e.box.x, y: d("y") ?? e.box.y, w: d("w") ?? e.box.w, h: d("h") ?? e.box.h)
        }
        p.groups[gi].slides[si].elements.append(e)
        Store.shared.update(p)
        return Outcome(text: "Placed \(m.name) on slide \(input["slide"] ?? "") of \(p.name) at \(Int(e.box.x)), \(Int(e.box.y)), \(Int(e.box.w)) by \(Int(e.box.h)).",
                       summary: "Placed \(m.name)")
    }
}
