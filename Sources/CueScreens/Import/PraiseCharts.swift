import AppKit
import CryptoKit
import Foundation
import Network

/// PraiseCharts: search PraiseCharts' catalog and the
/// church's PraiseCharts library, make lyric slides from a song's lyrics, and
/// put the chords from an owned Chords & Lyrics chart on a song (new or
/// already in the library).
///
/// Signs in with OAuth 1.0a: Churchfront's consumer key and secret (in the
/// keychain), then the church approves Churchfront Screens once on
/// praisecharts.com in the browser. The access token is kept in the keychain.
/// Lyrics come with every search result; the ChordPro chart downloads only for
/// songs the church owns.
@MainActor
enum PraiseCharts {
    static let consumerKeyKey = "praisecharts-consumer-key"
    static let consumerSecretKey = "praisecharts-consumer-secret"
    static let tokenKey = "praisecharts-token"
    static let tokenSecretKey = "praisecharts-token-secret"

    struct Problem: LocalizedError { var message: String; var errorDescription: String? { message } }

    static let api = "https://www.praisecharts.com/api"
    static let downloadBase = "https://api.praisecharts.com/v1.0"

    static var hasConsumer: Bool { (Keychain.get(consumerKeyKey) ?? "").isEmpty == false && (Keychain.get(consumerSecretKey) ?? "").isEmpty == false }
    static var signedIn: Bool { hasConsumer && (Keychain.get(tokenKey) ?? "").isEmpty == false }

    static func saveConsumer(key: String, secret: String) {
        Keychain.set(consumerKeyKey, key)
        Keychain.set(consumerSecretKey, secret)
    }

    static func signOut() {
        Keychain.set(tokenKey, "")
        Keychain.set(tokenSecretKey, "")
    }

    // MARK: OAuth 1.0a

    private static func enc(_ s: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
    }

    /// The Authorization header for a request. `query` is every query pair
    /// (keys may repeat, like skus[]); `extra` adds oauth_callback or
    /// oauth_verifier.
    static func authorization(method: String, url: String, query: [(String, String)], extra: [String: String] = [:],
                              token: String? = nil, tokenSecret: String? = nil) throws -> String {
        guard let ck = Keychain.get(consumerKeyKey), let cs = Keychain.get(consumerSecretKey), !ck.isEmpty, !cs.isEmpty else {
            throw Problem(message: "PraiseCharts isn't set up on this Mac: the consumer key and secret are missing. Add them in Settings, General, PraiseCharts.")
        }
        var oauth: [String: String] = [
            "oauth_consumer_key": ck,
            "oauth_nonce": UUID().uuidString.replacingOccurrences(of: "-", with: ""),
            "oauth_signature_method": "HMAC-SHA1",
            "oauth_timestamp": String(Int(Date().timeIntervalSince1970)),
            "oauth_version": "1.0",
        ]
        if let token, !token.isEmpty { oauth["oauth_token"] = token }
        for (k, v) in extra { oauth[k] = v }
        var raw: [(String, String)] = query
        for (k, v) in oauth { raw.append((k, v)) }
        let encoded: [(String, String)] = raw.map { (enc($0.0), enc($0.1)) }
        let pairs = encoded.sorted { (a: (String, String), b: (String, String)) -> Bool in
            a.0 == b.0 ? a.1 < b.1 : a.0 < b.0
        }
        let paramString = pairs.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
        let base = [method, enc(url), enc(paramString)].joined(separator: "&")
        let key = SymmetricKey(data: Data("\(enc(cs))&\(enc(tokenSecret ?? ""))".utf8))
        let sig = Data(HMAC<Insecure.SHA1>.authenticationCode(for: Data(base.utf8), using: key)).base64EncodedString()
        oauth["oauth_signature"] = sig
        return "OAuth " + oauth.sorted { $0.key < $1.key }.map { "\(enc($0.key))=\"\(enc($0.value))\"" }.joined(separator: ", ")
    }

    private static func send(_ method: String, _ url: String, query: [(String, String)] = [], extra: [String: String] = [:],
                             token: String? = nil, tokenSecret: String? = nil) async throws -> (Data, Int, String) {
        var comps = URLComponents(string: url)!
        if !query.isEmpty { comps.percentEncodedQuery = query.map { "\(enc($0.0))=\(enc($0.1))" }.joined(separator: "&") }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = method
        req.timeoutInterval = 30
        req.setValue(try authorization(method: method, url: url, query: query, extra: extra, token: token, tokenSecret: tokenSecret),
                     forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("Churchfront Screens", forHTTPHeaderField: "User-Agent")
        if method == "POST" { req.httpBody = Data() }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = resp as? HTTPURLResponse
        return (data, http?.statusCode ?? 0, http?.value(forHTTPHeaderField: "Content-Type") ?? "")
    }

    /// A signed GET with the church's token.
    static func get(_ url: String, query: [(String, String)] = []) async throws -> (Data, Int, String) {
        guard let tok = Keychain.get(tokenKey), let ts = Keychain.get(tokenSecretKey), !tok.isEmpty else {
            throw Problem(message: "PraiseCharts isn't signed in. Sign in under Settings, General, PraiseCharts.")
        }
        let r = try await send("GET", url, query: query, token: tok, tokenSecret: ts)
        if r.1 == 401 || (r.1 == 500 && String(decoding: r.0, as: UTF8.self).localizedCaseInsensitiveContains("signature")) {
            throw Problem(message: "PraiseCharts didn't accept the sign-in. Sign in again under Settings, General, PraiseCharts.")
        }
        return r
    }

    static func json(_ url: String, query: [(String, String)] = []) async throws -> [String: Any] {
        let (data, code, _) = try await get(url, query: query)
        guard (200..<300).contains(code), let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Problem(message: "PraiseCharts answered \(code).")
        }
        return obj
    }

    private static func formOrJSON(_ data: Data) -> [String: String] {
        if let j = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return j.compactMapValues { $0 as? String ?? ($0 as? Bool).map { $0 ? "true" : "false" } }
        }
        var out: [String: String] = [:]
        for part in String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "&") {
            let kv = part.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? String($0) }
            if kv.count == 2 { out[kv[0]] = kv[1] }
        }
        return out
    }

    /// The browser sign-in: a request token, the church approves on
    /// praisecharts.com, PraiseCharts sends the browser back to a one-time
    /// listener on this Mac, and the verifier becomes the access token.
    static func signIn() async throws -> String {
        let callback = OneShotCallback()
        let port = try await callback.start()
        defer { callback.stop() }
        let cb = "http://127.0.0.1:\(port)/praisecharts/callback"
        let (d1, c1, _) = try await send("POST", "\(api)/oauth/request_token", extra: ["oauth_callback": cb])
        let rt = formOrJSON(d1)
        guard (200..<300).contains(c1), let reqToken = rt["oauth_token"], let reqSecret = rt["oauth_token_secret"] else {
            throw Problem(message: "PraiseCharts didn't accept the consumer key and secret (\(c1)).")
        }
        NSWorkspace.shared.open(URL(string: "\(api)/oauth/authorize?oauth_token=\(enc(reqToken))")!)
        let back = try await callback.wait(seconds: 300)
        guard back["oauth_token"] == reqToken, let verifier = back["oauth_verifier"] else {
            throw Problem(message: "PraiseCharts didn't approve the sign-in.")
        }
        let (d2, c2, _) = try await send("POST", "\(api)/oauth/access_token", extra: ["oauth_verifier": verifier],
                                         token: reqToken, tokenSecret: reqSecret)
        let at = formOrJSON(d2)
        guard (200..<300).contains(c2), let tok = at["oauth_token"], let ts = at["oauth_token_secret"] else {
            throw Problem(message: "PraiseCharts didn't hand over the sign-in (\(c2)).")
        }
        Keychain.set(tokenKey, tok)
        Keychain.set(tokenSecretKey, ts)
        return try await accountName()
    }

    static func accountName() async throws -> String {
        let me = try await json("\(api)/v1.0/me")
        let org = (me["organization"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let name = (me["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        let credits = (me["credits"] as? [String: Any])?["total"].map { "\($0)" }
        return [org.isEmpty ? name : org, credits.map { "\($0) credits" }].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    // MARK: Songs

    struct Song: Identifiable {
        var id: Int
        var title: String
        var artist: String
        var key: String?             // the original key
        var keys: [String]           // keys the chart comes in
        var tempo: String
        var bpm: String
        var meter: String
        var ccli: String
        var copyright: String
        var authors: String
        var lyrics: String
        var ownsChords: Bool         // the Chords & Lyrics chart (W) is in the church's library
        var chordSKU: String?
        var url: String?

        var line: String {
            var bits = [artist, key.map { "key \($0)" }, bpm.isEmpty ? nil : "\(bpm) bpm", meter.isEmpty ? nil : meter].compactMap { $0 }.filter { !$0.isEmpty }
            bits.append(ownsChords ? "chords owned" : "lyrics only")
            return "\(title) (id \(id)): " + bits.joined(separator: ", ")
        }
    }

    static func song(_ item: [String: Any]) -> Song? {
        guard let id = item["id"] as? Int ?? Int("\(item["id"] ?? "")") else { return nil }
        let d = item["details"] as? [String: Any] ?? [:]
        let products = item["products"] as? [[String: Any]] ?? []
        let w = products.first { ($0["code"] as? String) == "W" } ?? products.first { ($0["has_chordpro"] as? Bool) == true }
        let perms = w?["permissions"] as? [String: Any] ?? [:]
        let owns = (perms["owns_file"] as? Bool ?? false) || (perms["in_library"] as? Bool ?? false) || (perms["can_download"] as? Bool ?? false)
        func names(_ k: String) -> String { (d[k] as? [String: Any])?["names"] as? String ?? "" }
        return Song(
            id: id,
            title: d["title"] as? String ?? "Untitled",
            artist: names("artists"),
            key: (d["original_key"] as? String).flatMap { $0.isEmpty ? nil : $0 },
            keys: (d["keys"] as? String ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty },
            tempo: d["tempo"] as? String ?? "",
            bpm: d["bpm"] as? String ?? "",
            meter: d["meter"] as? String ?? "",
            ccli: ((d["external_ids"] as? [String: Any])?["ccli_number"]).map { "\($0)" }.flatMap { $0 == "<null>" ? nil : $0 } ?? "",
            copyright: d["copyright_line"] as? String ?? "",
            authors: names("authors"),
            lyrics: d["lyrics"] as? String ?? "",
            ownsChords: owns && w != nil,
            chordSKU: w?["sku"] as? String,
            url: (d["links"] as? [String: Any])?["praisecharts"] as? String
        )
    }

    /// The church's library first, then the rest of the catalog.
    static func search(_ q: String, limit: Int = 10) async throws -> [Song] {
        let query: [(String, String)] = [("q", q), ("limit", String(limit)), ("product_types[]", "sheet_music")]
        let r = try await json("\(api)/v1.0/library/search", query: query)
        let owned = ((r["in_library"] as? [String: Any])?["items"] as? [[String: Any]] ?? []).compactMap(song)
        let other = ((r["other_results"] as? [String: Any])?["items"] as? [[String: Any]] ?? []).compactMap(song)
        var seen = Set<Int>()
        return (owned + other).filter { seen.insert($0.id).inserted }
    }

    static func find(_ ref: String) async throws -> Song {
        let t = ref.trimmingCharacters(in: .whitespaces)
        let hits = try await search(t, limit: 10)
        if let n = Int(t), let s = hits.first(where: { $0.id == n }) { return s }
        if let n = Int(t) {
            // An id search: the catalog search matches product codes too.
            let r = try await json("\(api)/v1.0/catalog/search", query: [("product_codes[]", "\(n)"), ("limit", "1")])
            if let s = ((r["arrangements"] as? [String: Any])?["items"] as? [[String: Any]] ?? []).compactMap(song).first(where: { $0.id == n }) { return s }
        }
        let want = ChordCharts.loose(t)
        if let s = hits.first(where: { ChordCharts.loose($0.title) == want }) ?? hits.first { return s }
        throw Problem(message: "PraiseCharts has nothing for \(t).")
    }

    /// The owned Chords & Lyrics chart as ChordPro text, in a key.
    static func chordPro(_ s: Song, key: String?) async throws -> String {
        guard let sku = s.chordSKU else { throw Problem(message: "\(s.title) has no Chords & Lyrics chart on PraiseCharts.") }
        var q: [(String, String)] = [("skus[]", sku), ("chordpro_option", "chordpro")]
        if let k = key ?? s.key { q.append(("keys[]", k)) }
        let (data, code, type) = try await get("\(downloadBase)/download", query: q)
        if code == 404 { throw Problem(message: "Your PraiseCharts library doesn't have the chord chart for \(s.title). Add it on praisecharts.com, then try again.") }
        guard (200..<300).contains(code) else { throw Problem(message: "PraiseCharts answered \(code) for the chord chart.") }
        if type.contains("zip") || data.starts(with: [0x50, 0x4B]) { return try unzipText(data) }
        if type.contains("pdf") { throw Problem(message: "PraiseCharts sent a PDF instead of ChordPro text for \(s.title).") }
        return String(decoding: data, as: UTF8.self)
    }

    private nonisolated static func unzipText(_ data: Data) throws -> String {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("praisecharts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let zip = dir.appendingPathComponent("chart.zip")
        try data.write(to: zip)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-q", "-o", zip.path, "-d", dir.appendingPathComponent("out").path]
        try p.run(); p.waitUntilExit()
        let files = (FileManager.default.enumerator(at: dir.appendingPathComponent("out"), includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { ["cho", "chopro", "chordpro", "txt", "pro"].contains($0.pathExtension.lowercased()) }
        guard let f = files.first, let text = try? String(contentsOf: f, encoding: .utf8) else {
            throw Problem(message: "PraiseCharts' download has no ChordPro file in it.")
        }
        return text
    }

    // MARK: Into the library

    struct Imported { var presentation: Presentation; var notes: [String] }

    /// The library's copy of the song, or a new song built from PraiseCharts'
    /// lyrics. Chords go on when the church owns the chart and the song has
    /// none yet (or `chords` forces it); `key` sets the playing key.
    static func importSong(_ s: Song, chords: Bool? = nil, key: String? = nil) async throws -> Imported {
        let store = Store.shared
        let want = ChordCharts.loose(s.title)
        let bare = ChordCharts.loose(s.title.replacingOccurrences(of: #"\s*\((Live|Radio|Acoustic|Single|Studio)[^)]*\)"#, with: "", options: .regularExpression))
        var notes: [String] = []
        var p: Presentation
        if let found = store.presentations.first(where: { $0.kind == .song && [want, bare].contains(ChordCharts.loose($0.name)) }) {
            p = found
            notes.append("already in the library as \(found.name)")
        } else {
            let lyrics = s.lyrics.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lyrics.isEmpty else { throw Problem(message: "PraiseCharts has no lyrics for \(s.title).") }
            let name = s.title.replacingOccurrences(of: #"\s*\((Live|Radio|Studio)\)\s*$"#, with: "", options: .regularExpression)
            p = Presentation(name: name, kind: .song)
            p.groups = LyricParser.parse(lyrics, linesPerSlide: slideLines(lyrics))
            p.themeID = nil   // follows its type's theme
            p.ccli.songNumber = s.ccli
            p.ccli.author = s.authors.isEmpty ? s.artist : s.authors
            p.ccli.publisher = s.copyright
            p.key = s.key
            notes.append("made from PraiseCharts' lyrics (\(p.groups.count) sections)")
        }
        let hasChords = p.groups.contains { $0.slides.contains { $0.chords != nil } }
        if chords == nil && hasChords {
            notes.append("it already has chords, so they stay (the chords action replaces them with PraiseCharts')")
        }
        if chords ?? !hasChords {
            if s.ownsChords {
                let text = try await chordPro(s, key: nil)
                var c = ChordChart.parse(text)
                if c.key == nil { c.key = s.key }
                let r = ChordChart.attach(c, to: p)
                if r.matched > 0 {
                    p = r.presentation
                    notes.append("chords on \(r.matched) of \(r.total) lines\(r.total > 0 && Double(r.matched) / Double(r.total) < 0.67 ? " (check the words against the chart)" : "")")
                } else {
                    notes.append("the chord chart's words don't match the slides, so no chords went on")
                }
            } else if chords == true {
                throw Problem(message: "Your PraiseCharts library doesn't have the Chords & Lyrics chart for \(s.title). Add it on praisecharts.com first.")
            } else {
                notes.append("no chords (the chart isn't in your PraiseCharts library)")
            }
        }
        if let k = key?.trimmingCharacters(in: .whitespaces), !k.isEmpty, Transpose.pitch(k.replacingOccurrences(of: "m", with: "")) != nil {
            p.playKey = k
            notes.append("plays in \(k)")
        }
        store.update(p)
        return Imported(presentation: p, notes: notes)
    }

    /// PraiseCharts writes a section as long lines. Long lines go two to a
    /// slide; short ones up to four.
    static func slideLines(_ lyrics: String) -> Int {
        let lines = lyrics.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && LyricParser.sectionName($0) == nil }
        guard !lines.isEmpty else { return 0 }
        let avg = lines.map(\.count).reduce(0, +) / lines.count
        return avg > 34 ? 2 : 4
    }
}

/// True the first time only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var used = false
    func take() -> Bool { lock.lock(); defer { lock.unlock() }; if used { return false }; used = true; return true }
}

/// A listener on 127.0.0.1 for one OAuth callback.
final class OneShotCallback: @unchecked Sendable {
    private var listener: NWListener?
    private var continuation: CheckedContinuation<[String: String], Error>?
    private let lock = NSLock()

    func start() async throws -> UInt16 {
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        listener = l
        l.newConnectionHandler = { [weak self] c in self?.serve(c) }
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            l.stateUpdateHandler = { st in
                switch st {
                case .ready: if once.take() { k.resume(returning: l.port?.rawValue ?? 0) }
                case .failed(let e): if once.take() { k.resume(throwing: e) }
                default: break
                }
            }
            l.start(queue: .global())
        }
    }

    func wait(seconds: Double) async throws -> [String: String] {
        try await withCheckedThrowingContinuation { k in
            lock.lock(); continuation = k; lock.unlock()
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in
                self?.finish(.failure(PraiseCharts.Problem(message: "The PraiseCharts sign-in timed out. Try again.")))
            }
        }
    }

    func stop() { listener?.cancel(); listener = nil }

    private func finish(_ r: Result<[String: String], Error>) {
        lock.lock(); let k = continuation; continuation = nil; lock.unlock()
        k?.resume(with: r)
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: .global())
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            let head = String(decoding: data ?? Data(), as: UTF8.self).components(separatedBy: "\r\n").first ?? ""
            let path = head.split(separator: " ").dropFirst().first.map(String.init) ?? ""
            let items = URLComponents(string: "http://x" + path)?.queryItems ?? []
            var q: [String: String] = [:]
            for i in items { q[i.name] = i.value ?? "" }
            let ok = path.hasPrefix("/praisecharts/callback") && q["oauth_token"] != nil
            let body = ok ? "<html><body style=\"font-family:-apple-system;padding:40px\"><h2>PraiseCharts is linked to Churchfront Screens.</h2><p>You can close this tab.</p></body></html>"
                          : "<html><body>Not found</body></html>"
            let resp = "HTTP/1.1 \(ok ? "200 OK" : "404 Not Found")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
            c.send(content: Data(resp.utf8), completion: .contentProcessed { _ in c.cancel() })
            if ok { self?.finish(.success(q)) }
        }
    }
}

/// PraiseCharts for the assistant and the MCP connector.
@MainActor
enum PraiseChartsTools {
    typealias Outcome = AssistantTools.Outcome

    nonisolated(unsafe) static let definitions: [[String: Any]] = [[
        "name": "praisecharts", "eager_input_streaming": true,
        "description": """
            PraiseCharts. status says whether it's signed in and the account; search finds songs (the church's \
            PraiseCharts library first, then the catalog) with key, tempo and whether the church owns the chord chart; \
            import makes a song from PraiseCharts' lyrics (sections, CCLI number, key), or uses the library's copy when \
            there is one, and puts the chords on when the church owns the Chords & Lyrics chart; chords puts an owned \
            chart's chords on a song already in the library. song is a PraiseCharts id from search or a title.
            """,
        "input_schema": ["type": "object", "properties": [
            "action": ["type": "string", "enum": ["status", "search", "import", "chords"]],
            "query": ["type": "string", "description": "Search words: title and artist"],
            "song": ["type": "string", "description": "PraiseCharts id or title"],
            "key": ["type": "string", "description": "Key the band plays it in (import)"],
            "presentation": ["type": "string", "description": "Library song to put chords on (chords); defaults to the PraiseCharts title"],
        ], "required": ["action"]],
    ]]

    static func run(_ input: [String: Any]) async throws -> Outcome {
        switch input["action"] as? String ?? "status" {
        case "search":
            let q = (input["query"] as? String) ?? (input["song"] as? String) ?? ""
            let songs = try await PraiseCharts.search(q)
            return Outcome(text: songs.isEmpty ? "Nothing on PraiseCharts for \(q)." : songs.map(\.line).joined(separator: "\n"))
        case "import":
            guard let ref = (input["song"] as? String) ?? (input["query"] as? String) else { throw PraiseCharts.Problem(message: "Say which song.") }
            let s = try await PraiseCharts.find(ref)
            let r = try await PraiseCharts.importSong(s, key: input["key"] as? String)
            return Outcome(text: "\(r.presentation.name): " + r.notes.joined(separator: ", ") + ".", summary: "PraiseCharts: \(r.presentation.name)")
        case "chords":
            guard let ref = (input["song"] as? String) ?? (input["presentation"] as? String) else { throw PraiseCharts.Problem(message: "Say which song.") }
            let s = try await PraiseCharts.find(ref)
            if let name = input["presentation"] as? String {
                let want = ChordCharts.loose(name)
                guard Store.shared.presentations.contains(where: { ChordCharts.loose($0.name) == want }) else {
                    throw PraiseCharts.Problem(message: "There's no song called \(name) in the library.")
                }
                var s2 = s; s2.title = name
                let r = try await PraiseCharts.importSong(s2, chords: true)
                return Outcome(text: "\(r.presentation.name): " + r.notes.joined(separator: ", ") + ".", summary: "Chords: \(r.presentation.name)")
            }
            let r = try await PraiseCharts.importSong(s, chords: true)
            return Outcome(text: "\(r.presentation.name): " + r.notes.joined(separator: ", ") + ".", summary: "Chords: \(r.presentation.name)")
        default:
            guard PraiseCharts.hasConsumer else { return Outcome(text: "PraiseCharts isn't set up: the consumer key and secret are missing (Settings, General, PraiseCharts).") }
            guard PraiseCharts.signedIn else { return Outcome(text: "PraiseCharts isn't signed in. Someone signs in once under Settings, General, PraiseCharts.") }
            return Outcome(text: "PraiseCharts is signed in: " + (try await PraiseCharts.accountName()))
        }
    }
}
