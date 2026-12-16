import Foundation

/// Moving a church off ProPresenter in one step: with
/// ProPresenter open on this Mac, read its playlists, timers and messages
/// through its network API and recreate them here. Playlist items are matched
/// to the library by name, and a song the library lacks is imported from
/// ProPresenter's own files first. ProPresenter is only read, never changed.
@MainActor
enum ProPresenterLive {
    struct Report { var lines: [String] = [] }
    struct Problem: LocalizedError { var message: String; var errorDescription: String? { message } }

    /// ProPresenter's API port: its own setting, which changes between
    /// launches unless fixed in its Network preferences.
    static var port: Int? {
        if let v = CFPreferencesCopyAppValue("networkPort" as CFString, "com.renewedvision.propresenter" as CFString) as? Int { return v }
        if let s = CFPreferencesCopyAppValue("networkPort" as CFString, "com.renewedvision.propresenter" as CFString) as? String { return Int(s) }
        return nil
    }

    static func get(_ path: String, port: Int) async throws -> Any {
        guard let url = URL(string: "http://127.0.0.1:\(port)/\(path)") else { throw Problem(message: "Bad address \(path).") }
        var req = URLRequest(url: url)
        req.timeoutInterval = 4
        let (data, _) = try await URLSession.shared.data(for: req)
        return try JSONSerialization.jsonObject(with: data)
    }

    static func run(playlists: Bool = true, timers: Bool = true, messages: Bool = true, port given: Int? = nil) async throws -> Report {
        guard let port = given ?? port else {
            throw Problem(message: "Couldn't find ProPresenter's network port. Turn on Network in ProPresenter's settings.")
        }
        do { _ = try await get("version", port: port) } catch {
            throw Problem(message: "ProPresenter didn't answer on port \(port). Open ProPresenter and turn on Network in its settings.")
        }
        var r = Report()
        let store = Store.shared

        if timers, let list = try? await get("v1/timers", port: port) as? [[String: Any]] {
            var added = 0
            for t in list {
                guard let name = (t["id"] as? [String: Any])?["name"] as? String,
                      !store.show.timers.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
                var def = TimerDef(name: name)
                def.allowsOverrun = t["allows_overrun"] as? Bool ?? true
                if let c = t["countdown"] as? [String: Any] {
                    def.kind = .countdown
                    def.duration = (c["duration"] as? Double) ?? Double(c["duration"] as? Int ?? 300)
                } else if let c = t["count_down_to_time"] as? [String: Any] {
                    def.kind = .countdownToTime
                    if let secs = (c["time_of_day"] as? Double) ?? (c["time_of_day"] as? Int).map(Double.init) {
                        def.target = Calendar.current.startOfDay(for: Date()).addingTimeInterval(secs)
                    }
                } else {
                    def.kind = .elapsed
                }
                store.editShow { $0.timers.append(def) }
                added += 1
            }
            r.lines.append("Timers: \(added) added" + (added < list.count ? ", \(list.count - added) already here" : ""))
        }

        if messages, let list = try? await get("v1/messages", port: port) as? [[String: Any]] {
            var added = 0
            for m in list {
                guard let name = (m["id"] as? [String: Any])?["name"] as? String,
                      let template = m["message"] as? String,
                      !store.show.messages.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { continue }
                store.editShow { $0.messages.append(MessageDef(name: name, template: template)) }
                added += 1
            }
            r.lines.append("Messages: \(added) added" + (added < list.count ? ", \(list.count - added) already here" : ""))
        }

        if playlists, let list = try? await get("v1/playlists", port: port) as? [[String: Any]] {
            for entry in flatten(list) {
                guard let id = entry.id, !store.show.playlists.contains(where: { $0.name.caseInsensitiveCompare(entry.name) == .orderedSame }),
                      let detail = try? await get("v1/playlist/\(id)", port: port) as? [String: Any] else {
                    r.lines.append("Playlist \(entry.name): already here, left alone")
                    continue
                }
                var pl = Playlist(name: entry.name)
                var missing: [String] = []
                for item in detail["items"] as? [[String: Any]] ?? [] {
                    let name = (item["id"] as? [String: Any])?["name"] as? String ?? ""
                    switch item["type"] as? String {
                    case "header":
                        var h = PlaylistItem(kind: .header(name))
                        if let c = item["header_color"] as? [String: Double] {
                            h.color = RGBA(r: c["red"] ?? 1, g: c["green"] ?? 1, b: c["blue"] ?? 1, a: c["alpha"] ?? 1)
                        }
                        pl.items.append(h)
                    case "presentation":
                        guard let p = await find(name) else { missing.append(name); continue }
                        var it = PlaylistItem(kind: .presentation(p.id))
                        let arr = ((item["presentation_info"] as? [String: Any])?["arrangement_name"] as? String) ?? ""
                        if !arr.isEmpty, let a = p.arrangements.first(where: { $0.name.caseInsensitiveCompare(arr) == .orderedSame }) {
                            it.arrangementID = a.id
                        }
                        pl.items.append(it)
                    case "placeholder":
                        pl.items.append(PlaylistItem(kind: .placeholder(name.isEmpty ? "Placeholder" : name)))
                    default:
                        if !name.isEmpty { missing.append(name) }
                    }
                }
                store.editShow { $0.playlists.append(pl) }
                let songs = pl.items.filter { if case .presentation = $0.kind { return true } else { return false } }.count
                r.lines.append("Playlist \(entry.name): \(songs) items" + (missing.isEmpty ? "" : "; not found: \(missing.joined(separator: ", "))"))
            }
        }
        return r
    }

    /// Playlists, including those inside playlist folders.
    private static func flatten(_ list: [[String: Any]]) -> [(id: String?, name: String)] {
        var out: [(String?, String)] = []
        for e in list {
            let idd = e["id"] as? [String: Any]
            if (e["field_type"] as? String) == "playlist" { out.append((idd?["uuid"] as? String, idd?["name"] as? String ?? "Playlist")) }
            if let kids = e["children"] as? [[String: Any]] { out += flatten(kids) }
        }
        return out
    }

    /// The library's copy, or ProPresenter's file brought in: an exact name
    /// first (here, then in ProPresenter's libraries), then a loose one, so
    /// "Amazing Grace (Claude test)" never lands on the hymn "Amazing Grace".
    private static func find(_ name: String) async -> Presentation? {
        let store = Store.shared
        let exact = name.trimmingCharacters(in: .whitespaces)
        if let p = store.presentations.first(where: { $0.name.caseInsensitiveCompare(exact) == .orderedSame }) { return p }
        let files = (FileManager.default.enumerator(at: Importer.proPresenterLibraries, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension.lowercased() == "pro" }
        func bring(_ file: URL) async -> Presentation? {
            _ = await Importer.run([file])
            let base = ProPresenterImport.cleanTitle(file.deletingPathExtension().lastPathComponent)
            return store.presentations.first(where: { $0.name.caseInsensitiveCompare(base) == .orderedSame })
                ?? store.presentations.first(where: { $0.name.caseInsensitiveCompare(exact) == .orderedSame })
        }
        if let f = files.first(where: { $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(exact) == .orderedSame }),
           let p = await bring(f) { return p }
        let want = ChordCharts.loose(name)
        if let p = store.presentations.first(where: { ChordCharts.loose($0.name) == want }) { return p }
        if let f = files.first(where: { ChordCharts.loose($0.deletingPathExtension().lastPathComponent) == want }) { return await bring(f) }
        return nil
    }
}
