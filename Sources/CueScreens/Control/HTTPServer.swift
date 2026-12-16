import Foundation
import Network

struct HTTPRequest: Sendable {
    var method: String
    var path: String
    var query: [String: String]
    var headers: [String: String]           // lowercased names
    var body: Data
    var peer = ""                           // the sender's address, filled in by the server

    var bodyText: String { String(decoding: body, as: UTF8.self) }
}

struct HTTPResponse: Sendable {
    var status: Int
    var contentType: String
    var body: Data

    static func json(_ object: Any, status: Int = 200) -> HTTPResponse {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return HTTPResponse(status: status, contentType: "application/json; charset=utf-8", body: data)
    }

    static func error(_ status: Int, _ message: String) -> HTTPResponse {
        json(["ok": false, "error": message], status: status)
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 200: "OK"
        case 204: "No Content"
        case 400: "Bad Request"
        case 401: "Unauthorized"
        case 404: "Not Found"
        case 405: "Method Not Allowed"
        case 413: "Payload Too Large"
        case 429: "Too Many Requests"
        default: "Error"
        }
    }

    var encoded: Data {
        var head = "HTTP/1.1 \(status) \(HTTPResponse.reason(status))\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// A small HTTP/1.1 server: one request a connection, then close.
final class HTTPServer: NetServer, @unchecked Sendable {
    static let maxRequest = 1_048_576
    /// True for the presentation-API compatibility port: it answers only `/version` and `/v1/...`.
    var compatAPI = false

    override func accepted(_ c: NWConnection) {
        receive(c, buffer: Data())
        queue.asyncAfter(deadline: .now() + 15) { [weak self] in self?.close(c) }   // slow or idle clients
    }

    private func receive(_ c: NWConnection, buffer: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buf = buffer
            if let data { buf.append(data) }
            if buf.count > HTTPServer.maxRequest {
                self.respond(c, .error(413, "request too large"))
                return
            }
            switch HTTPServer.parse(buf) {
            case .complete(var req):
                req.peer = NetServer.peer(c)
                onMain {
                    let resp = self.compatAPI ? PresentationAPI.serve(req) : RemoteAPI.respond(req)
                    self.queue.async { self.respond(c, resp) }
                }
            case .bad:
                self.respond(c, .error(400, "bad request"))
            case .incomplete:
                if isComplete || error != nil { self.close(c); return }
                self.receive(c, buffer: buf)
            }
        }
    }

    private func respond(_ c: NWConnection, _ r: HTTPResponse) {
        c.send(content: r.encoded, contentContext: .finalMessage, isComplete: true,
               completion: .contentProcessed { [weak self] _ in
                   self?.queue.asyncAfter(deadline: .now() + 0.2) { self?.close(c) }
               })
    }

    enum Parse { case incomplete, bad, complete(HTTPRequest) }

    static func parse(_ buf: Data) -> Parse {
        let sep = Data("\r\n\r\n".utf8)
        guard let range = buf.range(of: sep) else { return .incomplete }
        let head = String(decoding: buf[buf.startIndex..<range.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        guard !lines.isEmpty else { return .bad }
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count >= 2 else { return .bad }
        var headers: [String: String] = [:]
        for l in lines {
            guard let colon = l.firstIndex(of: ":") else { continue }
            let k = l[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let v = l[l.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[k] = v
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard length >= 0, length <= maxRequest else { return .bad }
        let bodyStart = range.upperBound
        guard buf.count - (bodyStart - buf.startIndex) >= length else { return .incomplete }
        let body = Data(buf[bodyStart..<(bodyStart + length)])

        let target = String(requestLine[1])
        var path = target
        var query: [String: String] = [:]
        if let q = target.firstIndex(of: "?") {
            path = String(target[..<q])
            for pair in target[target.index(after: q)...].split(separator: "&") {
                // Empty parts kept, so "?=" or "?=x" is a pair with no name (skipped), never an empty split.
                let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard !kv.isEmpty else { continue }
                guard let k = decode(kv[0]), !k.isEmpty else { continue }
                query[k] = kv.count > 1 ? (decode(kv[1]) ?? kv[1]) : ""
            }
        }
        path = path.removingPercentEncoding ?? path
        return .complete(HTTPRequest(method: String(requestLine[0]).uppercased(), path: path,
                                     query: query, headers: headers, body: body))
    }

    private static func decode(_ s: String) -> String? {
        s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
}

// MARK: - The API

@MainActor
enum RemoteAPI {
    static func respond(_ req: HTTPRequest) -> HTTPResponse {
        var path = req.path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }

        if path == "/" || path == "/index.html" || path == "/remote" {
            guard req.method == "GET" || req.method == "HEAD" else { return .error(405, "method not allowed") }
            return HTTPResponse(status: 200, contentType: "text/html; charset=utf-8", body: Data(RemotePage.html.utf8))
        }
        guard path.hasPrefix("/api/") else { return .error(404, "not found") }

        // Security: a web page open on any computer must not be able to drive or read this API.
        if let refusal = browserRefusal(req) { return refusal }
        // From another computer the remote password is required (it travels in a header, never in the address).
        // From this Mac it's required only when one is set, so Companion on the same Mac needs no setup.
        let password = Store.shared.show.control.remotePassword
        let fromThisMac = NetAccess.isLoopback(req.peer)
        if !fromThisMac && password.isEmpty {
            return .error(401, "set a remote password in Setup > Network to use the remote from another computer")
        }
        if !password.isEmpty {
            if PasswordGuard.isLockedOut(req.peer) { return .error(429, "too many wrong passwords; try again in a minute") }
            let given = req.headers["x-password"] ?? ""
            guard constantTimeEqual(given, password) else {
                // Only a wrong password counts; asking without one is how the remote learns it needs one.
                if !given.isEmpty { PasswordGuard.failed(req.peer) }
                return .error(401, "password required")
            }
            PasswordGuard.succeeded(req.peer)
        }

        switch (req.method, path) {
        case ("GET", "/api/status"):
            return .json(status())
        case ("GET", "/api/presentations"):
            return .json(Store.shared.presentations.map { p in
                ["id": p.id.uuidString, "name": p.name, "kind": p.kind.rawValue,
                 "slideCount": p.ordered().count] as [String: Any]
            })
        case ("GET", "/api/presentation"):
            let live = Live.shared
            let id = req.query["id"].flatMap(UUID.init(uuidString:))
                ?? live.slide?.presentationID ?? live.focusPresentationID
            guard let p = Store.shared.presentation(id) else { return .error(404, "no such presentation") }
            return .json(presentation(p))
        case ("GET", "/api/playlists"):
            return .json(Store.shared.numberedPlaylists.enumerated().map { i, pl in   // newest is 1
                var d = playlist(pl); d["number"] = i + 1; return d
            })
        case ("GET", "/api/looks"):
            let current = Store.shared.currentLook.id
            return .json(Store.shared.show.looks.map {
                ["id": $0.id.uuidString, "name": $0.name, "active": $0.id == current] as [String: Any]
            })
        case ("GET", "/api/macros"):
            return .json(Store.shared.show.macros.map {
                ["id": $0.id.uuidString, "name": $0.name, "color": hex($0.color)] as [String: Any]
            })
        case ("GET", "/api/catalog"):
            return .json(catalog())
        case ("GET", "/api/command"), ("POST", "/api/command"):
            var text = req.query["c"] ?? req.query["command"] ?? ""
            if text.isEmpty && req.method == "POST" { text = req.bodyText }
            let lines = NetworkControl.lines(Data(text.utf8))
            guard !lines.isEmpty else { return .error(400, "no command") }
            var ok = true
            for l in lines { ok = TextCommand.run(l, source: "HTTP") && ok }
            return ok ? .json(["ok": true]) : .error(400, "unknown command")
        case ("GET", "/api/trigger"), ("POST", "/api/trigger"):
            guard let id = req.query["presentation"].flatMap(UUID.init(uuidString:)),
                  let p = Store.shared.presentation(id) else { return .error(404, "no such presentation") }
            let n = Int(req.query["slide"] ?? "1") ?? 1        // 1 based
            guard n >= 1, n <= p.ordered().count else { return .error(400, "no such slide") }
            Live.shared.perform(.triggerSlide(presentation: id, index: n - 1), source: "HTTP")
            return .json(["ok": true])
        default:
            return .error(404, "not found")
        }
    }

    /// Refuses what only a web browser would send from another site, without getting in the way of controllers
    /// (Companion, Stream Deck, scripts), which send none of these headers:
    /// - a Host that isn't an address, localhost or a .local name (DNS rebinding: a site's own name pointed at this Mac);
    /// - an Origin from another site (a page's fetch or form);
    /// - Sec-Fetch-Site cross-site or same-site (an <img> or no-cors request from another page).
    static func browserRefusal(_ req: HTTPRequest) -> HTTPResponse? {
        let hostHeader = (req.headers["host"] ?? "").lowercased()
        let host = hostName(hostHeader)
        if !host.isEmpty && !isAddressOrLocalName(host) { return .error(403, "unexpected host") }
        if let origin = req.headers["origin"]?.lowercased(), origin != "null" {
            let o = origin.components(separatedBy: "://").last ?? origin
            if o != hostHeader { return .error(403, "cross-site request refused") }
        } else if req.headers["origin"] == "null" {
            return .error(403, "cross-site request refused")
        }
        if let site = req.headers["sec-fetch-site"]?.lowercased(), site == "cross-site" || site == "same-site" {
            return .error(403, "cross-site request refused")
        }
        return nil
    }

    static func hostName(_ hostHeader: String) -> String {
        var h = hostHeader
        if h.hasPrefix("[") { return String(h.dropFirst().prefix { $0 != "]" }) }   // [::1]:57133
        if let colon = h.lastIndex(of: ":"), h.filter({ $0 == ":" }).count == 1 { h = String(h[..<colon]) }
        return h
    }

    static func isAddressOrLocalName(_ h: String) -> Bool {
        if h == "localhost" || h.hasSuffix(".local") { return true }
        if h.contains(":") { return true }                                       // an IPv6 address
        let parts = h.split(separator: ".")
        if parts.count == 4, parts.allSatisfy({ UInt8($0) != nil }) { return true }  // an IPv4 address
        let mine = (Host.current().localizedName ?? "").lowercased().replacingOccurrences(of: " ", with: "-")
        return !mine.isEmpty && (h == mine || h == mine + ".local")
    }

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for i in 0..<max(x.count, y.count) { diff |= (i < x.count ? x[i] : 0) ^ (i < y.count ? y[i] : 0) }
        return diff == 0
    }

    /// Everything a controller like CueStack lists to pick from, in one call
    ///: names first, since commands find things by name; ids alongside.
    static func catalog() -> [String: Any] {
        let store = Store.shared, show = store.show
        func named<T>(_ list: [T], _ name: (T) -> String, _ id: (T) -> UUID) -> [[String: Any]] {
            list.map { ["id": id($0).uuidString, "name": name($0)] }
        }
        func collections(_ list: [ItemCollection], _ names: [UUID: String]) -> [[String: Any]] {
            list.map { ["name": $0.name, "items": $0.items.compactMap { names[$0] }] }
        }
        func slides(_ p: Presentation) -> [[String: Any]] {
            p.ordered().map { ps in
                let first = ps.slide.plainText.split(separator: "\n").first.map(String.init) ?? ""
                return ["number": ps.index + 1, "group": ps.group.name, "label": ps.slide.label, "text": first] as [String: Any]
            }
        }
        return [
            "app": "CueScreens",
            "looks": named(show.looks, \.name, \.id),
            "macros": named(show.macros, \.name, \.id),
            "macroCollections": collections(show.macroCollections, Dictionary(uniqueKeysWithValues: show.macros.map { ($0.id, $0.name) })),
            "overlays": named(show.props, \.name, \.id),
            "overlayCollections": collections(show.propCollections, Dictionary(uniqueKeysWithValues: show.props.map { ($0.id, $0.name) })),
            "messages": show.messages.map { ["id": $0.id.uuidString, "name": $0.name, "tokens": $0.tokens] as [String: Any] },
            "timers": named(show.timers, \.name, \.id),
            "media": show.media.map { ["id": $0.id.uuidString, "name": $0.name] },
            "audioPlaylists": show.audioPlaylists.map { ["id": $0.id.uuidString, "name": $0.name, "tracks": $0.tracks.map(\.name)] as [String: Any] },
            "playlists": store.numberedPlaylists.enumerated().map { n, pl in
                ["id": pl.id.uuidString, "name": pl.name, "number": n + 1,
                 "items": pl.items.enumerated().map { i, item -> [String: Any] in
                     var d: [String: Any] = ["number": i + 1]
                     switch item.kind {
                     case .presentation(let pid):
                         d["kind"] = "presentation"
                         if let p = store.presentation(pid) { d["name"] = p.name; d["slides"] = slides(p) }
                     case .header(let h): d["kind"] = "header"; d["name"] = h
                     case .placeholder(let n): d["kind"] = "placeholder"; d["name"] = n
                     case .media(let m): d["kind"] = "media"; d["name"] = m.name
                     }
                     return d
                 }] as [String: Any]
            },
            "presentations": store.presentations.map { p in
                ["id": p.id.uuidString, "name": p.name, "kind": p.kind.rawValue, "slides": slides(p)] as [String: Any]
            },
        ]
    }

    static func hex(_ c: RGBA) -> String {
        func b(_ v: Double) -> Int { Int((min(1, max(0, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", b(c.r), b(c.g), b(c.b))
    }

    static func status() -> [String: Any] {
        let live = Live.shared, store = Store.shared
        let p = live.presentation(for: live.slide)
        let cur = live.currentSlide
        let next = live.nextSlide
        let shown = p ?? store.presentation(live.focusPresentationID)
        let look = store.currentLook
        var d: [String: Any] = [
            "presentation": p?.name ?? "",
            "presentationID": p?.id.uuidString ?? "",
            "focusPresentationID": live.focusPresentationID?.uuidString ?? "",
            "shownPresentationID": shown?.id.uuidString ?? "",
            "shownModified": shown.map { $0.modified.timeIntervalSince1970 } ?? 0,
            "slideIndex": live.slide?.index ?? -1,
            "slideNumber": (live.slide?.index).map { $0 + 1 } ?? 0,
            "slideCount": p?.ordered().count ?? 0,
            "current": cur?.slide.plainText ?? "",
            "next": next?.slide.plainText ?? "",
            "group": cur?.group.name ?? "",
            "groupColor": cur.map { hex($0.group.color) } ?? "",
            "nextGroup": next?.group.name ?? "",
            "notes": cur?.slide.notes ?? "",
            "look": look.name,
            "lookID": look.id.uuidString,
            "stageMessage": live.stageMessage ?? "",
            "message": live.message?.text ?? "",
            "logo": live.logo,
            "announcement": live.presentation(for: live.announcement)?.name ?? "",
            "media": live.media?.name ?? "",
            "props": store.show.props.filter { live.props.contains($0.id) }.map(\.name),
        ]
        // Director (or another playback app) over Churchfront Sync: CueLights holds song lights while it isn't playing.
        let sync = PlaybackSync.shared
        let heard = sync.lastHeard.map { Date().timeIntervalSince($0) < 5 } ?? false
        var pb: [String: Any] = ["connected": heard || !sync.directors.isEmpty || !sync.peers.isEmpty, "playing": sync.playing, "position": sync.position]
        if let s = sync.song { pb["song"] = s }
        if let s = sync.currentSection { pb["section"] = s }
        if let id = sync.presentationID { pb["presentationID"] = id.uuidString }
        if let t = DirectorFeed.shared.tempo, let track = DirectorFeed.shared.trackBPM {
            pb["bpm"] = t.bpm; pb["downbeat"] = t.downbeat; pb["trackBPM"] = track
        }
        d["playback"] = pb
        d["timers"] = store.show.timers.map { t -> [String: Any] in
            let v = live.timerValue(t.id)
            return ["id": t.id.uuidString, "name": t.name, "value": Live.format(seconds: v),
                    "seconds": v, "running": live.timers[t.id]?.running ?? false]
        }
        if let pl = store.playlist(live.slide?.playlistID ?? live.focusPlaylistID) {
            d["playlist"] = pl.name
            d["playlistID"] = pl.id.uuidString
            d["itemIndex"] = live.slide?.itemIndex ?? live.focusItemIndex ?? -1
        }
        return d
    }

    static func presentation(_ p: Presentation) -> [String: Any] {
        // When each slide plays in the song's track (Director sync), for apps that follow the music (CueLights).
        let times = Dictionary(p.timedOrder().map { ($0.index, $0.time) }, uniquingKeysWith: { a, _ in a })
        let slides = p.ordered().map { s -> [String: Any] in
            var d: [String: Any] = ["index": s.index, "number": s.index + 1, "group": s.group.name, "color": hex(s.group.color),
             "label": s.slide.label, "text": s.slide.plainText, "enabled": s.slide.enabled]
            if let t = times[s.index] { d["time"] = t }
            return d
        }
        var seen = Set<UUID>()
        var groups: [[String: Any]] = []
        for s in p.ordered() where !seen.contains(s.group.id) {
            seen.insert(s.group.id)
            groups.append(["id": s.group.id.uuidString, "name": s.group.name, "color": hex(s.group.color)])
        }
        var out: [String: Any] = ["id": p.id.uuidString, "name": p.name, "kind": p.kind.rawValue,
                "modified": p.modified.timeIntervalSince1970, "groups": groups, "slides": slides]
        // Song details for apps that design around the music (CueLights): additive, older readers ignore them.
        if let k = p.playKey ?? p.key { out["key"] = k }
        if !p.ccli.author.isEmpty { out["author"] = p.ccli.author }
        if !p.timeline.isEmpty { out["timed"] = true }
        // The band's loudness each second, by part, for CueLights to light each section for its energy.
        if let l = p.loudness, !l.isEmpty, !p.timeline.isEmpty { out["loudness"] = l.mapValues { $0.map { Double($0) } } }
        return out
    }

    static func playlist(_ pl: Playlist) -> [String: Any] {
        let store = Store.shared
        let items = pl.items.enumerated().map { i, item -> [String: Any] in
            var d: [String: Any] = ["index": i, "number": i + 1, "id": item.id.uuidString]
            switch item.kind {
            case .presentation(let pid):
                d["kind"] = "presentation"
                d["presentationID"] = pid.uuidString
                d["name"] = store.presentation(pid)?.name ?? "Missing presentation"
            case .header(let h):
                d["kind"] = "header"
                d["name"] = h
                if let c = item.color { d["color"] = c.hexString }
            case .placeholder(let n):
                d["kind"] = "placeholder"
                d["name"] = n
            case .media(let m):
                d["kind"] = "media"
                d["name"] = m.name
            }
            return d
        }
        return ["id": pl.id.uuidString, "name": pl.name, "items": items]
    }
}

/// Slows down guessing the remote password: five wrong passwords from one address within a minute lock that
/// address out for a minute. Other addresses, and the right password from anywhere else, are unaffected.
@MainActor
enum PasswordGuard {
    static let limit = 5
    static let window: TimeInterval = 60
    static let lockout: TimeInterval = 60

    private static var misses: [String: [Date]] = [:]
    private static var lockedUntil: [String: Date] = [:]

    static func isLockedOut(_ peer: String, now: Date = Date()) -> Bool {
        let key = NetAccess.normal(peer)
        guard let until = lockedUntil[key] else { return false }
        if until > now { return true }
        lockedUntil[key] = nil
        return false
    }

    static func failed(_ peer: String, now: Date = Date()) {
        let key = NetAccess.normal(peer)
        var recent = (misses[key] ?? []).filter { now.timeIntervalSince($0) < window }
        recent.append(now)
        if recent.count >= limit {
            lockedUntil[key] = now.addingTimeInterval(lockout)
            misses[key] = nil
            controlLog("Web remote: too many wrong passwords from \(key); refused for a minute")
        } else {
            misses[key] = recent
        }
        if misses.count > 256 { misses = misses.filter { $0.value.contains { now.timeIntervalSince($0) < window } } }
    }

    static func succeeded(_ peer: String) {
        misses[NetAccess.normal(peer)] = nil
    }

    static func reset() { misses = [:]; lockedUntil = [:] }
}
