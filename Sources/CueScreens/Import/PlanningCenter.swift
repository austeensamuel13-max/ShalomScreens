import Foundation

/// Planning Center Services: the church's plan becomes the
/// playlist. Headers stay headers, songs match the library (or are built from
/// Planning Center's lyrics and chord chart when the library lacks them), the
/// plan's key becomes the song's playing key, and the arrangement's sequence
/// becomes its arrangement.
///
/// Signs in with a Personal Access Token (an application ID and secret the
/// church makes at api.planningcenteronline.com), kept in the keychain.
@MainActor
enum PlanningCenter {
    static let appIDKey = "planningcenter.appid"
    static let secretKey = "planningcenter.secret"

    struct Problem: LocalizedError { var message: String; var errorDescription: String? { message } }

    static let liveBase = "https://api.planningcenteronline.com"

    /// Debug builds can point at the stand-in server (Tools/dev/pco_mock.py). A release build always talks to
    /// Planning Center itself, so nothing in the environment can send a church's credentials somewhere else.
    static var base: String {
        #if DEBUG
        return ProcessInfo.processInfo.environment["CUESCREENS_PCO_BASE"] ?? liveBase
        #else
        return liveBase
        #endif
    }

    /// The stand-in server's "id:secret", debug builds only. A release build reads only the keychain.
    static var testToken: [String]? {
        #if DEBUG
        return ProcessInfo.processInfo.environment["CUESCREENS_PCO_TOKEN"]?.split(separator: ":", maxSplits: 1).map(String.init)
        #else
        return nil
        #endif
    }
    static var signedIn: Bool { Keychain.get(appIDKey)?.isEmpty == false && Keychain.get(secretKey)?.isEmpty == false }

    static func save(appID: String, secret: String) {
        Keychain.set(appIDKey, appID.trimmingCharacters(in: .whitespacesAndNewlines))
        Keychain.set(secretKey, secret.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: HTTP

    static func get(_ path: String) async throws -> [String: Any] {
        // Debug tests pass a token for the stand-in server instead of touching the keychain.
        let testToken = Self.testToken
        guard let id = testToken?.first ?? Keychain.get(appIDKey), let secret = (testToken?.count == 2 ? testToken?.last : nil) ?? Keychain.get(secretKey),
              !id.isEmpty, !secret.isEmpty else {
            throw Problem(message: "Planning Center isn't connected. Add a Personal Access Token in Settings, General, Planning Center.")
        }
        guard let url = URL(string: path.hasPrefix("http") ? path : base + path) else { throw Problem(message: "Bad address \(path).") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        req.setValue("Basic " + Data("\(id):\(secret)".utf8).base64EncodedString(), forHTTPHeaderField: "Authorization")
        req.setValue("Churchfront Screens", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw Problem(message: "Planning Center didn't accept the token. Check the application ID and secret.") }
        if code == 403 { throw Problem(message: "This Planning Center token can't see Services. Give it access to Services.") }
        guard (200..<300).contains(code), let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Problem(message: "Planning Center answered \(code).")
        }
        return obj
    }

    private static func rows(_ obj: [String: Any]) -> [[String: Any]] { obj["data"] as? [[String: Any]] ?? [] }
    private static func attrs(_ r: [String: Any]) -> [String: Any] { r["attributes"] as? [String: Any] ?? [:] }
    private static func relID(_ r: [String: Any], _ name: String) -> String? {
        ((r["relationships"] as? [String: Any])?[name] as? [String: Any]).flatMap { ($0["data"] as? [String: Any])?["id"] as? String }
    }

    // MARK: Reading

    struct ServiceType { var id: String; var name: String }
    struct Plan { var id: String; var title: String; var dates: String; var date: Date? }

    static func serviceTypes() async throws -> [ServiceType] {
        rows(try await get("/services/v2/service_types?per_page=50")).map {
            ServiceType(id: $0["id"] as? String ?? "", name: attrs($0)["name"] as? String ?? "Service")
        }
    }

    static func plans(_ serviceType: String) async throws -> [Plan] {
        let iso = ISO8601DateFormatter()
        return rows(try await get("/services/v2/service_types/\(serviceType)/plans?filter=future&order=sort_date&per_page=10")).map {
            let a = attrs($0)
            return Plan(id: $0["id"] as? String ?? "", title: a["title"] as? String ?? "",
                        dates: a["dates"] as? String ?? "", date: (a["sort_date"] as? String).flatMap { iso.date(from: $0) })
        }
    }

    /// A service type by id or name, the first when none is given.
    static func serviceType(_ v: String?) async throws -> ServiceType {
        let all = try await serviceTypes()
        guard !all.isEmpty else { throw Problem(message: "This Planning Center account has no service types.") }
        guard let v, !v.isEmpty else { return all[0] }
        if let t = all.first(where: { $0.id == v || $0.name.caseInsensitiveCompare(v) == .orderedSame }) { return t }
        if let t = all.first(where: { $0.name.lowercased().contains(v.lowercased()) }) { return t }
        throw Problem(message: "No service type called \(v). There are: \(all.map(\.name).joined(separator: ", ")).")
    }

    // MARK: Importing

    struct Result { var playlist: String; var lines: [String] }

    /// The plan (by id, or the next one) as a playlist. A playlist already
    /// made from this plan is replaced, so pulling again after the worship
    /// leader edits the plan keeps one copy.
    static func importPlan(serviceType: String?, plan planID: String?) async throws -> Result {
        let type = try await PlanningCenter.serviceType(serviceType)
        let plans = try await PlanningCenter.plans(type.id)
        guard let plan = planID.flatMap({ p in plans.first { $0.id == p } }) ?? plans.first else {
            throw Problem(message: "\(type.name) has no upcoming plans.")
        }
        let obj = try await get("/services/v2/service_types/\(type.id)/plans/\(plan.id)/items?include=song,arrangement,key&per_page=100")
        var included: [String: [String: Any]] = [:]
        for inc in obj["included"] as? [[String: Any]] ?? [] {
            if let t = inc["type"] as? String, let id = inc["id"] as? String { included["\(t)/\(id)"] = attrs(inc) }
        }
        let items = rows(obj).sorted { (attrs($0)["sequence"] as? Int ?? 0) < (attrs($1)["sequence"] as? Int ?? 0) }

        let store = Store.shared
        var pl = Playlist(name: type.name + " · " + (plan.dates.isEmpty ? plan.title : plan.dates), date: plan.date)
        var lines: [String] = []
        for item in items {
            let a = attrs(item)
            let title = (a["title"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            switch a["item_type"] as? String ?? "item" {
            case "header":
                pl.items.append(PlaylistItem(kind: .header(title)))
            case "song":
                let song = relID(item, "song").flatMap { included["Song/\($0)"] } ?? [:]
                let arr = relID(item, "arrangement").flatMap { included["Arrangement/\($0)"] } ?? [:]
                let key = relID(item, "key").flatMap { included["Key/\($0)"] } ?? [:]
                let name = (song["title"] as? String) ?? title
                let (p, how) = songPresentation(name: name, song: song, arrangement: arr,
                                                key: (key["name"] as? String) ?? (key["starting_key"] as? String) ?? (a["key_name"] as? String))
                if let p {
                    var it = PlaylistItem(kind: .presentation(p.id))
                    it.arrangementID = p.arrangementID
                    pl.items.append(it)
                }
                lines.append("\(name): \(how)")
            default:
                // Announcements, the message, the offering: the library's copy when there is one.
                let want = ChordCharts.loose(title)
                if let p = store.presentations.first(where: { ChordCharts.loose($0.name) == want }) {
                    pl.items.append(PlaylistItem(kind: .presentation(p.id)))
                } else if !title.isEmpty {
                    pl.items.append(PlaylistItem(kind: .header(title)))
                }
            }
        }
        store.editShow { s in
            s.playlists.removeAll { $0.name == pl.name }
            s.playlists.append(pl)
        }
        UIState.shared.playlistID = pl.id
        return Result(playlist: pl.name, lines: lines)
    }

    /// The library's copy of a song, or one built from Planning Center's
    /// lyrics. Either way the plan's key and the arrangement's order apply.
    private static func songPresentation(name: String, song: [String: Any], arrangement: [String: Any], key: String?) -> (Presentation?, String) {
        let store = Store.shared
        let want = ChordCharts.loose(name)
        var notes: [String] = []
        var p: Presentation
        if let found = store.presentations.first(where: { ChordCharts.loose($0.name) == want }) {
            p = found
            notes.append("in the library")
        } else if let lyrics = arrangement["lyrics"] as? String, !lyrics.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            p = Presentation(name: name, kind: .song)
            p.groups = LyricParser.parse(lyrics)
            p.themeID = nil   // follows its type's theme
            if let author = song["author"] as? String { p.ccli.author = author }
            if let n = song["ccli_number"] { p.ccli.songNumber = "\(n)" }
            notes.append("built from Planning Center's lyrics")
        } else {
            return (nil, "not in the library, and Planning Center has no lyrics for it")
        }
        // Chords: Planning Center's chart, when the song has none yet.
        if !p.groups.contains(where: { $0.slides.contains { $0.chords != nil } }),
           let chart = arrangement["chord_chart"] as? String, chart.contains("[") {
            var c = ChordChart.parse(chart)
            if c.key == nil { c.key = arrangement["chord_chart_key"] as? String }
            let r = ChordChart.attach(c, to: p)
            if r.matched > 0 { p = r.presentation; notes.append("chords on \(r.matched) of \(r.total) lines") }
        }
        if let k = key?.trimmingCharacters(in: .whitespaces), !k.isEmpty, Transpose.pitch(k.replacingOccurrences(of: "m", with: "")) != nil {
            p.playKey = k
            notes.append("plays in \(k)")
        }
        // The arrangement's sequence: ["Verse 1", "Chorus", "Verse 2", "Chorus"].
        if let seq = arrangement["sequence"] as? [String], !seq.isEmpty {
            let ids = seq.compactMap { s in
                p.groups.first { $0.name.caseInsensitiveCompare(s) == .orderedSame }?.id
                    ?? p.groups.first { ChordCharts.loose($0.name) == ChordCharts.loose(s) }?.id
            }
            if ids.count >= max(1, seq.count / 2) {
                let arrName = (arrangement["name"] as? String) ?? "Planning Center"
                p.arrangements.removeAll { $0.name == arrName }
                let a = Arrangement(name: arrName, groupIDs: ids)
                p.arrangements.append(a)
                p.arrangementID = a.id
                notes.append("arrangement \(arrName)")
            }
        }
        store.update(p)
        return (p, notes.joined(separator: ", "))
    }
}

/// Planning Center for the assistant.
@MainActor
enum PlanningCenterTools {
    typealias Outcome = AssistantTools.Outcome

    nonisolated(unsafe) static let definitions: [[String: Any]] = [[
        "name": "planning_center", "eager_input_streaming": true,
        "description": """
            Planning Center Services. status says whether it's connected; service_types lists them; plans lists a \
            service type's upcoming plans; import makes the plan (the next one unless plan is given) into a playlist: \
            headers, songs matched to the library or built from Planning Center's lyrics and chord charts, each song's \
            key and arrangement. Importing the same plan again replaces its playlist.
            """,
        "input_schema": ["type": "object", "properties": [
            "action": ["type": "string", "enum": ["status", "service_types", "plans", "import"]],
            "service_type": ["type": "string", "description": "Name or id; the first one if omitted"],
            "plan": ["type": "string", "description": "Plan id from plans; the next plan if omitted"],
        ], "required": ["action"]],
    ]]

    static func run(_ input: [String: Any]) async throws -> Outcome {
        switch input["action"] as? String ?? "status" {
        case "service_types":
            let t = try await PlanningCenter.serviceTypes()
            return Outcome(text: t.map { "\($0.name) (id \($0.id))" }.joined(separator: "\n"))
        case "plans":
            let type = try await PlanningCenter.serviceType(input["service_type"] as? String)
            let plans = try await PlanningCenter.plans(type.id)
            return Outcome(text: "\(type.name):\n" + plans.map { "\($0.dates) \($0.title.isEmpty ? "" : "· \($0.title) ")(id \($0.id))" }.joined(separator: "\n"))
        case "import":
            let r = try await PlanningCenter.importPlan(serviceType: input["service_type"] as? String, plan: input["plan"] as? String)
            return Outcome(text: "Made the playlist \(r.playlist).\n" + r.lines.joined(separator: "\n"), summary: "Planning Center: \(r.playlist)")
        default:
            return Outcome(text: PlanningCenter.signedIn ? "Planning Center is connected." : "Planning Center isn't connected. The church adds a Personal Access Token in Settings, General, Planning Center.")
        }
    }
}
