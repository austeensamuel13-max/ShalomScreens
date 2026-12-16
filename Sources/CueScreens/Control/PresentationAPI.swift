import Foundation

// MARK: - Presentation API compatibility
//
// Playback and show apps can drive a presentation app over the network API that ProPresenter publishes
// (renewedvision.com/propresenter/api, the OpenAPI document at openapi.propresenter.com). Churchfront Screens
// answers a small set of those requests on its own port, so such an app can drive it with nothing changed on its
// side: next and previous, triggering a slide or a group of a presentation (the active one, or one by its id),
// focusing a presentation, macros, looks, clearing a layer, and the live slide's text. The request and answer
// shapes come only from that public documentation; no ProPresenter code is used. Ids are this app's own
// presentation, macro and look ids; names work where an id is expected.
//
// ProPresenter is a registered trademark of Renewed Vision, LLC. Churchfront Screens is not affiliated with,
// endorsed by or sponsored by Renewed Vision.
//
// Safety: the published API has no password, so this is off in a new library and has its own port (50001 by
// default) that answers nothing else. Other computers reach it only with "Accept control from other computers"
// on and their address allowed (NetAccess, checked by NetServer before a byte is read), and a web page in a
// browser can't drive it (RemoteAPI.browserRefusal).
@MainActor
enum PresentationAPI {
    /// The compatibility port's whole answer: these paths only, never the remote's /api.
    static func serve(_ req: HTTPRequest) -> HTTPResponse {
        var path = req.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        if let refusal = RemoteAPI.browserRefusal(req) { return refusal }
        guard handles(path) else { return .error(404, "not found") }
        return respond(req, path: path)
    }

    static func handles(_ path: String) -> Bool { path.hasPrefix("/v1/") || path == "/version" || path == "/v1" }

    static func respond(_ req: HTTPRequest, path: String) -> HTTPResponse {
        let parts = path.split(separator: "/").map(String.init)      // ["v1", "presentation", "active", ...]
        let store = Store.shared, live = Live.shared
        func run(_ a: Action) -> HTTPResponse { live.perform(a, source: "Presentation API"); return HTTPResponse(status: 204, contentType: "text/plain", body: Data()) }
        func ok() -> HTTPResponse { HTTPResponse(status: 204, contentType: "text/plain", body: Data()) }

        if path == "/version" {
            return .json(["name": "Churchfront Screens", "platform": "mac", "os_version": ProcessInfo.processInfo.operatingSystemVersionString,
                          "host_description": "Churchfront Screens", "api_version": "v1"])
        }
        guard parts.first == "v1", parts.count >= 2 else { return .error(404, "not found") }
        let rest = Array(parts.dropFirst())

        switch rest[0] {
        case "trigger":
            switch rest.dropFirst().first {
            case "next": return run(.next)
            case "previous": return run(.previous)
            default: return .error(404, "not found")
            }

        case "presentation":
            guard rest.count >= 2 else { return .error(404, "not found") }
            // /v1/presentation/active | focused | <id> [/...]
            let which = rest[1]
            let p: Presentation?
            switch which {
            // Active is the live presentation, unless an app focused another one since: a playback app focuses a song as
            // it loads and then triggers its groups on "active", which must mean the new song, not the last one.
            case "active": p = store.presentation(focusedSinceLive ?? live.slide?.presentationID ?? live.focusPresentationID)
            case "focused": p = store.presentation(live.focusPresentationID ?? live.slide?.presentationID)
            default: p = presentation(named: which)
            }
            let tail = Array(rest.dropFirst(2))
            if tail.isEmpty {
                guard let p else { return .error(404, "no such presentation") }
                return .json(["presentation": json(p)])
            }
            guard let p else { return .error(404, "no such presentation") }
            switch tail[0] {
            case "focus":
                live.focusPresentationID = p.id
                focusedSinceLive = live.slide?.presentationID == p.id ? nil : p.id
                return ok()
            case "trigger":
                focusedSinceLive = nil
                return run(.triggerSlide(presentation: p.id, index: 0))
            case "group":
                // /group/<name>/trigger: the group's first slide in the presentation's order.
                guard tail.count >= 2 else { return .error(404, "not found") }
                let name = tail[1]
                let order = p.ordered()
                let hit = order.first { $0.group.name.caseInsensitiveCompare(name) == .orderedSame || $0.group.id.uuidString == name }
                    ?? order.first { $0.group.name.lowercased().hasPrefix(name.lowercased()) }
                guard let hit else { return .error(404, "no such group") }
                focusedSinceLive = nil
                // Director following a song through Churchfront Sync: Sync already has this section, and its
                // slides spread across it, so a second trigger from Director would pull the slide back.
                // And for a song with no slides here, "active" is still the last song: its group would be the
                // wrong words. While the feed is live the feed decides, whichever presentation was named.
                if DirectorFeed.shared.drives(p.id) || DirectorFeed.shared.following { return ok() }
                return run(.triggerSlide(presentation: p.id, index: hit.index))
            default:
                // /<index>/trigger, 0 based as the published API counts.
                guard let i = Int(tail[0]), i >= 0, i < p.ordered().count else { return .error(404, "no such slide") }
                focusedSinceLive = nil
                return run(.triggerSlide(presentation: p.id, index: i))
            }

        case "clear":
            guard rest.count >= 3 else { return .error(404, "not found") }
            if rest[1] == "layer" {
                switch rest[2].lowercased() {
                case "slide": return run(.clear(.slide))
                case "media", "video_input": return run(.clear(.media))
                case "audio": return run(.stopAudio)
                case "props": return run(.clear(.props))
                case "messages": return run(.clear(.messages))
                case "announcements": return run(.clear(.announcements))
                default: return .error(404, "no such layer")
                }
            }
            // A clear group: this app clears everything (its clears are by layer).
            return run(.clearAll)

        case "macro":
            guard rest.count >= 2, let m = find(store.show.macros, rest[1], name: \.name, id: \.id) else { return .error(404, "no such macro") }
            return run(.macro(m.id))
        case "macros":
            return .json(store.show.macros.enumerated().map { i, m in ["id": ident(m.id, m.name, i), "color": color(m.color)] as [String: Any] })

        case "look":
            guard rest.count >= 2, let l = find(store.show.looks, rest[1], name: \.name, id: \.id) else { return .error(404, "no such look") }
            return run(.setLook(l.id))
        case "looks":
            if rest.count >= 2, rest[1] == "current" {
                if req.method == "PUT" || req.method == "POST",
                   let o = (try? JSONSerialization.jsonObject(with: req.body)) as? [String: Any],
                   let id = (o["id"] as? [String: Any]).flatMap({ ($0["uuid"] as? String) ?? ($0["name"] as? String) }),
                   let l = find(store.show.looks, id, name: \.name, id: \.id) {
                    return run(.setLook(l.id))
                }
                let cur = store.currentLook
                return .json(["id": ident(cur.id, cur.name, store.show.looks.firstIndex { $0.id == cur.id } ?? 0)])
            }
            return .json(store.show.looks.enumerated().map { i, l in ["id": ident(l.id, l.name, i)] as [String: Any] })

        case "libraries":
            return .json([ident(libraryID, "Churchfront Screens Library", 0)])
        case "library":
            let items = store.presentations.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            return .json(["update_type": "all", "items": items.enumerated().map { i, p in ident(p.id, p.name, i) }])

        case "playlists":
            // Newest first, as numbered everywhere.
            return .json(store.numberedPlaylists.enumerated().map { i, pl in ["id": ident(pl.id, pl.name, i), "field_type": "playlist", "children": []] as [String: Any] })

        case "status":
            if rest.count >= 2, rest[1] == "slide" {
                let cur = live.currentSlide, next = live.nextSlide
                return .json(["current": ["text": cur?.slide.plainText ?? "", "notes": cur?.slide.notes ?? "", "uuid": cur?.slide.id.uuidString ?? ""],
                              "next": ["text": next?.slide.plainText ?? "", "notes": next?.slide.notes ?? "", "uuid": next?.slide.id.uuidString ?? ""]])
            }
            return .error(404, "not found")

        default:
            return .error(404, "not found")
        }
    }

    /// A presentation focused through the API after the live slide last changed presentation.
    private static var focusedSinceLive: UUID?

    // MARK: Shapes

    private static let libraryID = UUID(uuidString: "C0E5C2E0-0000-4000-8000-000000000001")!

    private static func ident(_ id: UUID, _ name: String, _ index: Int) -> [String: Any] { ["uuid": id.uuidString, "name": name, "index": index] }
    private static func color(_ c: RGBA) -> [String: Any] { ["red": c.r, "green": c.g, "blue": c.b, "alpha": c.a] }

    /// A presentation as the published API describes one: its groups in play order, each with its slides.
    static func json(_ p: Presentation) -> [String: Any] {
        var groups: [[String: Any]] = []
        var lastGroup: UUID? = nil
        for s in p.ordered() {
            let slide: [String: Any] = ["enabled": s.slide.enabled, "notes": s.slide.notes, "text": s.slide.plainText, "label": s.slide.label]
            if s.group.id == lastGroup, var g = groups.popLast() {
                g["slides"] = (g["slides"] as? [[String: Any]] ?? []) + [slide]
                groups.append(g)
            } else {
                groups.append(["name": s.group.name, "color": color(s.group.color), "slides": [slide]])
                lastGroup = s.group.id
            }
        }
        let index = Store.shared.presentations.firstIndex { $0.id == p.id } ?? 0
        return ["id": ident(p.id, p.name, index), "groups": groups, "has_timeline": false,
                "presentation_path": "", "destination": "presentation"]
    }

    private static func presentation(named s: String) -> Presentation? {
        let store = Store.shared
        if let id = UUID(uuidString: s), let p = store.presentation(id) { return p }
        return store.presentations.first { $0.name.caseInsensitiveCompare(s) == .orderedSame }
            ?? store.presentations.first { $0.name.lowercased().hasPrefix(s.lowercased()) }
    }

    private static func find<T>(_ list: [T], _ s: String, name: KeyPath<T, String>, id: KeyPath<T, UUID>) -> T? {
        if let u = UUID(uuidString: s), let hit = list.first(where: { $0[keyPath: id] == u }) { return hit }
        if let i = Int(s), list.indices.contains(i) { return list[i] }
        return list.first { $0[keyPath: name].caseInsensitiveCompare(s) == .orderedSame }
            ?? list.first { $0[keyPath: name].lowercased().hasPrefix(s.lowercased()) }
    }
}
