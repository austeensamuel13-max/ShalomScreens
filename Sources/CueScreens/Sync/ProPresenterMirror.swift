import Foundation

/// Following ProPresenter: ProPresenter keeps the room and this app runs one output beside it
/// (stream graphics, a stage display), showing the same song and slide. It reads ProPresenter 7's network API,
/// read only (GET), and puts the same slide up when it has the song.
///
/// This file is the part with no app in it: reading ProPresenter's answers and choosing this app's slide, so a
/// headless test can run it against the real ProPresenter. Endpoints, as ProPresenter 21.4 answers them and as
/// this Mac and its published OpenAPI document (openapi.propresenter.com):
/// - `GET /version`: `{"name", "platform", "os_version", "host_description": "ProPresenter 21.4", "api_version"}`.
/// - `GET /v1/presentation/slide_index`: `{"presentation_index": {"index": n, "presentation_id": {"uuid", "name",
///   "index"}}}`, or `{"presentation_index": null}` with nothing live.
/// - `GET /v1/status/slide`: `{"current": {"text", "notes", "uuid"}, "next": {...}}`, or 204 with nothing live.
/// - `GET /v1/presentation/<uuid>`: `{"presentation": {"id": {...}, "groups": [{"uuid", "name", "color", "slides":
///   [{"enabled", "notes", "text", "label", "size"}]}], "arrangements": [{"id": {...}, "groups": [group uuids]}],
///   "current_arrangement": ...}}`.
/// Whether `index` counts slides in the arrangement's order or the groups' order is not documented and nothing was
/// live to check, so both are tried and the one whose text is the live slide's text wins.
enum ProPresenterMirror {
    struct PPSlide: Hashable { var group: String; var slideInGroup: Int; var text: String }

    struct Presentation {
        var uuid: String
        var name: String
        var flat: [PPSlide]          // groups in order, each group's slides
        var arranged: [PPSlide]      // the current arrangement's order (the only one when none is chosen)
        var arrangementChosen = false   // "current_arrangement" names one ("" with one arrangement)
    }

    struct Live: Hashable { var uuid: String; var name: String; var index: Int }

    // MARK: Reading the answers

    static func version(_ data: Data) -> String? {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["host_description"] as? String
    }

    static func live(_ data: Data) -> Live? {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let pi = j["presentation_index"] as? [String: Any], let index = pi["index"] as? Int,
              let id = pi["presentation_id"] as? [String: Any], let uuid = id["uuid"] as? String else { return nil }
        return Live(uuid: uuid, name: id["name"] as? String ?? "", index: index)
    }

    /// The live slide's text, "" for a slide with none, nil when nothing is live (204, or no body).
    static func currentText(_ data: Data?) -> String? {
        guard let data, !data.isEmpty, let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let cur = j["current"] as? [String: Any] else { return nil }
        return cur["text"] as? String ?? ""
    }

    static func presentation(_ data: Data) -> Presentation? {
        guard let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let p = j["presentation"] as? [String: Any], let id = p["id"] as? [String: Any],
              let uuid = id["uuid"] as? String else { return nil }
        let groups = p["groups"] as? [[String: Any]] ?? []
        func slides(_ g: [String: Any]) -> [PPSlide] {
            let name = g["name"] as? String ?? ""
            return (g["slides"] as? [[String: Any]] ?? []).enumerated().map { PPSlide(group: name, slideInGroup: $0.offset, text: $0.element["text"] as? String ?? "") }
        }
        let flat = groups.flatMap(slides)
        var arranged = flat
        // The current arrangement: its id names one of `arrangements`; else the only one.
        let arrs = p["arrangements"] as? [[String: Any]] ?? []
        let currentID = ((p["current_arrangement"] as? [String: Any])?["uuid"] as? String) ?? (p["current_arrangement"] as? String)
        let arr = arrs.first { (($0["id"] as? [String: Any])?["uuid"] as? String) == currentID } ?? (arrs.count == 1 ? arrs[0] : nil)
        if let ids = arr?["groups"] as? [String], !ids.isEmpty {
            arranged = ids.compactMap { gid in groups.first { $0["uuid"] as? String == gid } }.flatMap(slides)
        }
        return Presentation(uuid: uuid, name: id["name"] as? String ?? "", flat: flat, arranged: arranged,
                            arrangementChosen: !(currentID ?? "").isEmpty)
    }

    // MARK: Choosing

    /// Text compared loosely: letters and digits only, so line breaks, zero width spaces and punctuation don't matter.
    static func norm(_ s: String) -> String {
        String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// A song name compared loosely ("Found In You" is "Found in You"; "(Live)" and "[feat. …]" dropped).
    static func looseName(_ s: String) -> String {
        norm(s.replacingOccurrences(of: #"\(.*?\)|\[.*?\]"#, with: "", options: .regularExpression))
    }

    /// The slide ProPresenter has live, by index, checked against its text.
    static func liveSlide(_ p: Presentation, index: Int, text: String?) -> PPSlide? {
        let want = text.map(norm)
        let options = (p.arrangementChosen ? [p.arranged, p.flat] : [p.flat, p.arranged]).compactMap { $0.indices.contains(index) ? $0[index] : nil }
        if let w = want, let hit = options.first(where: { norm($0.text) == w }) { return hit }
        if let w = want, !w.isEmpty, let hit = p.arranged.first(where: { norm($0.text) == w }) { return hit }
        return options.first
    }

    /// this app's slide for ProPresenter's: `ours` is the song's slides in play order (group name, slide within its
    /// group, text). The same words first (in the same group when the words repeat, then nearest the same place in the
    /// song), then the same group and slide number, then the group's first slide. Nil when nothing fits.
    static func pick(_ live: PPSlide, at ordinal: Int, of total: Int, in ours: [(group: String, slideInGroup: Int, text: String)]) -> Int? {
        guard !ours.isEmpty else { return nil }
        let place = total > 1 ? Double(ordinal) / Double(total - 1) * Double(ours.count - 1) : 0
        func nearest(_ idx: [Int]) -> Int? { idx.min { abs(Double($0) - place) < abs(Double($1) - place) } }
        let groupKey = GuideCalls.key(live.group)
        func sameGroup(_ i: Int) -> Bool { GuideCalls.key(ours[i].group) == groupKey }
        let w = norm(live.text)
        if !w.isEmpty {
            let same = ours.indices.filter { norm(ours[$0].text) == w }
            if let i = nearest(same.filter(sameGroup)) ?? nearest(same) { return i }
        }
        let slot = ours.indices.filter { sameGroup($0) && ours[$0].slideInGroup == live.slideInGroup }
        if let i = nearest(slot) { return i }
        let base = ours.indices.filter { GuideCalls.key(ours[$0].group).base == groupKey.base && ours[$0].slideInGroup == 0 }
        return nearest(base)
    }
}
