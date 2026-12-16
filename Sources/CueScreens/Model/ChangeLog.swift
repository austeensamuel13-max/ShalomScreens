import Foundation

/// One change to the library, for Edit mode's Changes list: who made it (Claude through the
/// connector, or someone at the Mac), what it was, when, and the library as it was before it.
struct ChangeEntry: Identifiable {
    enum Who: String { case ai = "AI", you = "You" }
    let id = UUID()
    let who: Who
    let name: String
    let at = Date()
    let before: Store.Snapshot
    var undone = false

    init(who: Who, name: String, before: Store.Snapshot) {
        self.who = who; self.name = name; self.before = before
    }

    /// The show's top-level parts as JSON objects, to tell which ones a change touched and put one back alone.
    static func parts(_ s: ShowConfig) -> [String: NSObject] {
        guard let d = try? JSONEncoder().encode(s),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return [:] }
        return o.compactMapValues { $0 as? NSObject }
    }

    /// Never taken back by one change: what the room sees now and how the screens are plugged in.
    static let untouchable: Set<String> = ["lookID"]

    static func partName(_ key: String) -> String {
        switch key {
        case "macros", "macroCollections": "macros"
        case "looks": "looks"
        case "themes", "typeThemes": "themes"
        case "playlists", "playlistFolders": "the service order"
        case "timers": "timers"
        case "messages": "messages"
        case "props", "propCollections": "overlays"
        case "stageLayouts": "stage layouts"
        case "screens", "canvases": "screens"
        case "audioPlaylists": "music playlists"
        case "media", "mediaCollections", "mediaFolders": "media"
        case "control", "mappings": "automation and control"
        case "serviceTimes": "service times"
        case "transition", "slideTransition", "mediaTransition": "transitions"
        case "lowerThirds": "lower thirds"
        default: "settings"
        }
    }

    /// A name for an operator's change to the show: what parts of it changed.
    static func describe(_ old: ShowConfig, _ new: ShowConfig) -> String {
        let a = parts(old), b = parts(new)
        let keys = Set(a.keys).union(b.keys).filter { a[$0] != b[$0] }.subtracting(untouchable)
        let names = Array(Set(keys.map(partName))).sorted()
        if names.isEmpty { return "Changed settings" }
        if names.count == 1, names[0] == "macros" {
            let was = Dictionary(old.macros.map { ($0.id, $0) }, uniquingKeysWith: { x, _ in x })
            let changed = new.macros.filter { was[$0.id] != $0 }
            if changed.count == 1 { return was[changed[0].id] == nil ? "Added the \(changed[0].name) macro" : "Changed the \(changed[0].name) macro" }
        }
        return "Changed " + (names.count > 2 ? names.prefix(2).joined(separator: ", ") + " and more" : names.joined(separator: " and "))
    }
}
