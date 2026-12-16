import Foundation

/// Tools that make the connector quicker for Claude (or any MCP client): fewer words to read
/// at the start of every chat and fewer round trips per job.
/// - get_now: what the operator is looking at and what's live, in a few hundred tokens.
/// - batch: several tool calls in one, one undo step.
/// - setup_tools: tools for setting a church up (outputs, canvases, streaming, imports...) are not
///   in the list every chat reads; this returns their definitions, and batch runs them.
@MainActor
enum ConnectorTools {
    nonisolated static let names = ["get_now", "batch", "setup_tools"]
    static func handles(_ name: String) -> Bool { names.contains(name) }

    /// Setup tools, left out of the tool list (still run through batch).
    nonisolated static let setupOnly: Set<String> = [
        "set_screen", "set_canvas", "set_look", "set_transition", "broadcast", "playback",
        "import_library", "import_propresenter", "collect_media",
        "create_timer", "create_message", "create_macro",
    ]

    nonisolated(unsafe) static let definitions: [[String: Any]] = {
        func tool(_ name: String, _ description: String, _ props: [String: Any], _ required: [String] = []) -> [String: Any] {
            ["name": name, "description": description, "input_schema": ["type": "object", "properties": props, "required": required]]
        }
        return [
            tool("get_now", "What the operator has open and what's on the screens right now: the open presentation and selected slide (\"this slide\"), the playlist and item, the live and next slide, media, music, look and timers. Small; use it before get_show for anything about \"this\" or \"now\".", [:]),
            tool("batch", "Run several tool calls in one, in order, as one undo step: {calls: [{tool, input}, ...]}. Stops at the first error unless keep_going. Use it for a run of edits, and to run setup tools (setup_tools lists them).",
                 ["calls": ["type": "array", "items": ["type": "object", "properties": [
                    "tool": ["type": "string"], "input": ["type": "object"]], "required": ["tool"]]],
                  "keep_going": ["type": "boolean", "description": "Run the rest after an error"]], ["calls"]),
            tool("setup_tools", "Definitions of the tools for setting a church up, run with batch: " + setupOnly.sorted().joined(separator: ", ") + ". Give names for just those.",
                 ["names": ["type": "array", "items": ["type": "string"]]]),
        ]
    }()

    static func run(_ name: String, _ input: [String: Any], confirm: (String) async -> Bool) async throws -> AssistantTools.Outcome {
        switch name {
        case "get_now": return .init(text: AssistantTools.json(now()))
        case "setup_tools":
            let want = Set((input["names"] as? [String]) ?? Array(setupOnly))
            let defs = AssistantTools.definitions.filter { want.contains($0["name"] as? String ?? "") && setupOnly.contains($0["name"] as? String ?? "") }
            return .init(text: AssistantTools.json(["run_with": "batch", "tools": defs.map { d in
                ["name": d["name"] ?? "", "description": d["description"] ?? "", "input_schema": d["input_schema"] ?? [:]]
            }]))
        case "batch":
            guard let calls = input["calls"] as? [[String: Any]], !calls.isEmpty else { throw AssistantTools.ToolError(message: "Give calls: [{tool, input}].") }
            let keepGoing = input["keep_going"] as? Bool ?? false
            var results: [[String: Any]] = []
            var summaries: [String] = []
            var failed = false
            for c in calls {
                let tool = c["tool"] as? String ?? ""
                if tool == "batch" { results.append(["tool": tool, "error": true, "result": "A batch can't hold a batch."]); failed = true; if keepGoing { continue } else { break } }
                let r = await AssistantTools.run(tool, c["input"] as? [String: Any] ?? [:], confirm: confirm)
                results.append(["tool": tool, "error": r.isError, "result": r.text])
                if let s = r.summary { summaries.append(s) }
                if r.isError { failed = true; if !keepGoing { break } }
            }
            let skipped = calls.count - results.count
            var out: [String: Any] = ["results": results]
            if skipped > 0 { out["skipped"] = skipped }
            return .init(text: AssistantTools.json(out), isError: failed && !keepGoing,
                         summary: summaries.isEmpty ? nil : summaries.joined(separator: "; "))
        default: throw AssistantTools.ToolError(message: "Unknown tool \(name).")
        }
    }

    /// The operator's view and the screens, small.
    static func now() -> [String: Any] {
        let store = Store.shared, ui = UIState.shared
        var d: [String: Any] = ["live": AssistantTools.liveState(), "mode": ui.showMode ? "show" : (ui.editing ? "editing slides" : "edit")]
        if let id = ui.presentationID, let p = store.presentation(id) {
            let order = p.ordered()
            var open: [String: Any] = ["id": p.id.uuidString, "name": p.name, "kind": p.kind.rawValue, "slides": order.count,
                                       "groups": p.groups.map(\.name)]
            if let a = p.arrangements.first(where: { $0.id == p.arrangementID }) { open["arrangement"] = a.name }
            d["open"] = open
            if let sid = ui.selectedSlideID, let ps = order.first(where: { $0.slide.id == sid }) {
                d["selected_slide"] = ["n": ps.index + 1, "id": sid.uuidString, "group": ps.group.name, "text": ps.slide.plainText,
                                       "notes": ps.slide.notes, "media": ps.slide.media?.name ?? ""] as [String: Any]
            }
        }
        if let pl = ui.playlistID.flatMap({ store.playlist($0) }) ?? store.currentPlaylist {
            var p: [String: Any] = ["id": pl.id.uuidString, "name": pl.name, "items": pl.items.count]
            if let i = ui.itemIndex, let it = pl.items[safe: i] {
                p["item"] = i + 1
                if case .presentation(let pid) = it.kind { p["item_name"] = it.label ?? store.presentation(pid)?.name ?? "" }
            }
            d["playlist"] = p
        }
        d["recent"] = Array(Live.shared.activity.suffix(5))
        // The vocal follower, when it is on.
        if store.show.control.vocalEnabled {
            let v = VocalFollow.shared
            d["singer"] = ["status": v.status, "where": v.state, "heard": v.heardWords.suffix(12).joined(separator: " "),
                           "last_move": v.lastMove, "level_db": Int(AudioDeck.shared.vocalLevels.0),
                           "behind_s": (v.latency * 100).rounded() / 100, "word_gap_s": (v.wordGap * 100).rounded() / 100, "lead_words": v.leadWords] as [String: Any]
        }
        return d
    }
}
