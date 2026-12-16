import Foundation

/// Text commands, shared by TCP, UDP, RossTalk, OSC and HTTP.
///
///     next | prev | previous | back
///     go to <command or group>               (go to slide 3, go to the bridge)
///     next item | prev item
///     clear [all] | clear slide|media|props|messages|announcements|logo|stage
///     logo
///     bible <reference>                      (KJV slides, first one shown)
///     camera [name]                          (a live video input on the media layer)
///     look <name> (or mode)   macro <name>   overlay <name> (or prop, toggles)
///     message <name> key=value;key=value     (one token: message <name> <value>)
///     hide message | hide stage
///     stage <text>
/// show mode [on|off|toggle] | edit mode | show|edit|stream|setup [page] (the operator window, as in CueStack)
///     timer start|stop|reset <name>
///     group <name>
///     slide <n>                              (1 based, live or focused presentation)
///     item <n> [slide <m>]                   (1 based, focused or first playlist)
///     playlist <name> item <n> [slide <m>]   (a spot in a named playlist)
///     media <name>                           (a media bin item)
/// canvas <canvas> <media> (a media bin item on a canvas)
///     canvas <canvas> clear                  (back to the main media layer)
///     presentation <name> [<n>]
///     pause | play | resume                  (media)
///
/// Case insensitive. Names match exactly first, then by prefix; a UUID
/// matches by id.
@MainActor
enum CommandParser {
    static func parse(_ text: String) -> [Action] {
        // Everyday phrasings for the music, in the order people say them.
        switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "stop music", "stop the music", "fade music", "fade out music", "fade the music": return [.stopAudio]
        case "next track", "next song in the music", "skip track": return [.nextTrack]
        default: break
        }
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = line.split(whereSeparator: \.isWhitespace).first else { return [] }
        let head = first.lowercased()
        let rest = String(line.dropFirst(first.count)).trimmingCharacters(in: .whitespaces)
        let lower = rest.lowercased()
        let words = lower.split(whereSeparator: \.isWhitespace).map(String.init)
        let store = Store.shared
        let live = Live.shared

        switch head {
        case "next", "go":
            // "go to slide 3", "go to the bridge"
            if head == "go", lower.hasPrefix("to ") {
                var target = String(rest.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                if target.lowercased().hasPrefix("the ") { target = String(target.dropFirst(4)) }
                let inner = parse(target)
                return inner.isEmpty && !target.isEmpty ? [.triggerGroup(name: target)] : inner
            }
            switch lower {
            case "", "slide": return [.next]
            case "item", "song": return [.nextItem]
            default: return []
            }
        case "prev", "previous", "back":
            switch lower {
            case "", "slide": return [.previous]
            case "item", "song": return [.previousItem]
            default: return []
            }
        case "clear":
            switch lower {
            case "", "all", "everything": return [.clearAll]
            case "slide", "slides", "text", "lyrics": return [.clear(.slide)]
            case "media", "video", "background": return [.clear(.media)]
            case "audio", "music": return [.stopAudio]      // the music only; video and pictures stay
            case "props", "prop", "overlays", "overlay": return [.clear(.props)]
            case "messages", "message": return [.clear(.messages)]
            case "announcements", "announcement": return [.clear(.announcements)]
            case "logo", "to logo": return [.clearToLogo]
            case "stage", "stage message": return [.hideStageMessage]
            default: return []
            }
        case "logo":
            return rest.isEmpty ? [.clearToLogo] : []
        case "bible", "scripture", "verse":
            // bible John 3:16: make the passage's slides and show the first
            guard let passages = try? Bible.kjv.passages(rest) else { return [] }
            let p = BibleTools.save(Bible.kjv.presentation(passages), addToService: false)
            return [.triggerSlide(presentation: p.id, index: 0)]
        case "music", "audio":
            // music <playlist> | music next | music stop
            switch lower {
            case "next", "skip": return [.nextTrack]
            case "stop", "off", "fade", "fade out": return [.stopAudio]
            default:
                return find(store.show.audioPlaylists, rest, name: \.name, id: \.id).map { [.playAudioPlaylist($0.id)] } ?? []
            }
        case "media":
            // media <name>: a media bin item on its layer
            return store.show.media.first { $0.name.caseInsensitiveCompare(rest) == .orderedSame }
                .map { [.playMedia($0)] }
                ?? find(store.show.media, rest, name: \.name, id: \.id).map { [.playMedia($0)] } ?? []
        case "canvas":
            // canvas <canvas name> <media name> | canvas <canvas name> clear. The canvas name is the longest
            // match at the start, so names with spaces work.
            let byLength = store.show.canvases.sorted { $0.name.count > $1.name.count }
            guard let c = byLength.first(where: { lower.hasPrefix($0.name.lowercased()) }) else { return [] }
            let what = String(rest.dropFirst(c.name.count)).trimmingCharacters(in: .whitespaces)
            if ["", "clear", "off", "main", "stop"].contains(what.lowercased()) { return [.canvasMedia(canvas: c.id, media: nil)] }
            let m = store.show.media.first { $0.name.caseInsensitiveCompare(what) == .orderedSame } ?? find(store.show.media, what, name: \.name, id: \.id)
            return m.map { [.canvasMedia(canvas: c.id, media: $0)] } ?? []
        case "span":
            // span <canvas name> [on|off|toggle]: one picture across the canvas's screens, or each screen its own.
            let byLength = store.show.canvases.sorted { $0.name.count > $1.name.count }
            guard let c = byLength.first(where: { lower.hasPrefix($0.name.lowercased()) }) ?? (store.show.canvases.count == 1 ? store.show.canvases.first : nil)
            else { return [] }
            let named = lower.hasPrefix(c.name.lowercased())
            let what = (named ? String(rest.dropFirst(c.name.count)) : rest).trimmingCharacters(in: .whitespaces).lowercased()
            switch what {
            case "on", "across", "yes": return [.spanCanvas(canvas: c.id, on: true)]
            case "off", "separate", "each", "no": return [.spanCanvas(canvas: c.id, on: false)]
            case "", "toggle": return [.spanCanvas(canvas: c.id, on: nil)]
            default: return []
            }
        case "playlist":
            // playlist <name> item <n> [slide <m>]: a spot in a named playlist
            guard let m = rest.range(of: #"^(.+?)\s+item\s+(\d+)(?:\s+slide\s+(\d+))?$"#, options: [.regularExpression, .caseInsensitive]) else { return [] }
            let parts = String(rest[m]).components(separatedBy: .whitespaces).filter { !$0.isEmpty }
            guard let itemAt = parts.lastIndex(where: { $0.lowercased() == "item" }),
                  let n = Int(parts[itemAt + 1]), n >= 1 else { return [] }
            let name = parts[..<itemAt].joined(separator: " ")
            let slide = parts.count > itemAt + 3 ? (Int(parts[itemAt + 3]) ?? 1) : 1
            guard let pl = find(store.show.playlists, name, name: \.name, id: \.id), n <= pl.items.count, slide >= 1 else { return [] }
            return [.triggerPlaylistItem(playlist: pl.id, item: n - 1, slide: slide - 1)]
        case "ndi":
            // ndi [source]: an NDI source on the media layer
            return (try? AssistantTools.mediaRef("ndi " + rest)).map { [.playMedia($0)] } ?? []
        case "window", "app":
            // window <app>: another app's window on the media layer
            return (try? AssistantTools.mediaRef("window " + rest)).map { [.playMedia($0)] } ?? []
        case "camera", "input":
            // camera [name]: a live video input on the media layer
            return (try? AssistantTools.mediaRef("camera " + rest)).map { [.playMedia($0)] } ?? []
        case "look", "mode":
            return find(store.show.looks, rest, name: \.name, id: \.id).map { [.setLook($0.id)] } ?? []
        case "macro":
            return find(store.show.macros, rest, name: \.name, id: \.id).map { [.macro($0.id)] } ?? []
        case "prop", "overlay":
            return find(store.show.props, rest, name: \.name, id: \.id).map { [.toggleProp($0.id)] } ?? []
        case "message":
            if lower == "hide" || lower == "clear" { return [.hideMessage] }
            return message(rest)
        case "hide":
            switch lower {
            case "message", "messages": return [.hideMessage]
            case "stage", "stage message": return [.hideStageMessage]
            default: return []
            }
        case "stage":
            // stage layout <name>: that layout on every stage screen
            if words.first?.lowercased() == "layout" {
                var name = words.dropFirst().joined(separator: " ")
                // stage layout <name> on <screen>: one stage screen only
                var screen: UUID? = nil
                if let r = name.range(of: " on ", options: [.caseInsensitive, .backwards]) {
                    let sname = String(name[r.upperBound...])
                    if let s = store.show.screens.first(where: { $0.name.caseInsensitiveCompare(sname) == .orderedSame }) {
                        screen = s.id
                        name = String(name[..<r.lowerBound])
                    }
                }
                return find(store.show.stageLayouts, name, name: \.name, id: \.id).map { [.setStageLayout(screen: screen, layout: $0.id)] } ?? []
            }
            return rest.isEmpty ? [.hideStageMessage] : [.stageMessage(rest)]
        case "show", "edit", "stream", "setup", "engineer", "broadcast", "operator", "programmer":
            // show mode [on|off|toggle], edit mode (named as in CueStack).
            // The modes by name, each with an optional page (the older names still work):
            //   show [clock] | edit [slides|macros|tools|service|library|looks|canvases|clock]
            //   stream [on|off|live|setup] | setup [video out|video in|audio|midi|network|sync]
            let mode: UIState.Mode? = words.first == "mode" ? nil : UIState.Mode.named(head)
            if let mode {
                let page = words.joined(separator: " ")
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    let ui = UIState.shared
                    switch mode {
                    case .operate:
                        ui.mode = .operate
                        if page == "clock" { ui.clockPanel = true }
                    case .program:
                        ui.mode = .program
                        switch page {
                        case "slides": ui.sidebar = .playlists; ui.inspector = .slide
                        case "macros": ui.sidebar = .playlists; ui.bottom = .macros; ui.browserOff = false; ui.inspector = .macro
                        case "clock": ui.sidebar = .playlists; ui.bottom = .clock; ui.browserOff = false
                        case "tools", "screens": ui.sidebar = .playlists; ui.inspector = .tools
                        default:
                            if let m = UIState.SidebarMode.allCases.first(where: { $0.rawValue.lowercased() == page }) { ui.sidebar = m }
                        }
                    case .broadcast:
                        if page == "on" || page == "off" { Broadcast.shared.enabled = page == "on"; return }
                        ui.mode = .broadcast
                        if let p = UIState.BroadcastPage.allCases.first(where: { $0.rawValue.lowercased() == page }) { ui.broadcastPage = p }
                    case .engineer:
                        ui.mode = .engineer
                        if !page.isEmpty, let p = UIState.EngineerPage.allCases.first(where: { $0.rawValue.lowercased().hasPrefix(page) }) { ui.engineerPage = p }
                    }
                } }
                switch mode {
                case .operate: return [.showMode(true)]
                case .program: return [.showMode(false)]
                default: return [.wait(0)]   // done above; a step that does nothing, so the reply isn't "unknown command"
                }
            }
            guard words.first == "mode" else { return [] }
            let w = words.dropFirst().first
            if head == "edit" { return w == nil ? [.showMode(false)] : [] }
            switch w {
            case nil, "on", "1", "true", "yes": return [.showMode(true)]
            case "off", "0", "false", "no": return [.showMode(false)]
            case "toggle": return [.showMode(nil)]
            default: return []
            }
        case "timer":
            guard let verb = words.first else { return [] }
            let name = String(rest.dropFirst(verb.count)).trimmingCharacters(in: .whitespaces)
            let timers = store.show.timers
            let t = name.isEmpty ? (timers.count == 1 ? timers.first : nil)
                                 : find(timers, name, name: \.name, id: \.id)
            guard let t else { return [] }
            switch verb {
            case "start": return [.startTimer(t.id)]
            case "stop", "pause": return [.stopTimer(t.id)]
            case "reset": return [.resetTimer(t.id)]
            case "restart": return [.resetTimer(t.id), .startTimer(t.id)]
            default: return []
            }
        case "group":
            guard !rest.isEmpty else { return [] }
            return [.triggerGroup(name: groupName(rest) ?? rest)]
        case "slide":
            guard words.count == 1, let n = Int(words[0]), n >= 1,
                  let pid = live.slide?.presentationID ?? live.focusPresentationID,
                  let p = store.presentation(pid), n <= p.ordered().count else { return [] }
            return [.triggerSlide(presentation: pid, index: n - 1)]
        case "item":
            // item <n> [slide <m>]
            guard let n = words.first.flatMap({ Int($0) }), n >= 1 else { return [] }
            var slide = 1
            if words.count == 3, words[1] == "slide", let m = Int(words[2]), m >= 1 { slide = m }
            else if words.count == 2, let m = Int(words[1]), m >= 1 { slide = m }
            else if words.count != 1 { return [] }
            guard let pl = store.playlist(live.focusPlaylistID) ?? store.numberedPlaylists.first,
                  n <= pl.items.count else { return [] }
            return [.triggerPlaylistItem(playlist: pl.id, item: n - 1, slide: slide - 1)]
        case "presentation", "song":
            return presentation(rest)
        case "pause":
            return rest.isEmpty || lower == "media" ? [.pauseMedia] : []
        case "play", "resume":
            return rest.isEmpty || lower == "media" ? [.resumeMedia] : []
        default:
            return []
        }
    }

    // MARK: Names

    /// UUID first, then exact name, then name prefix. Case insensitive.
    static func find<T>(_ items: [T], _ query: String, name: (T) -> String, id: (T) -> UUID) -> T? {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return nil }
        if let u = UUID(uuidString: q), let hit = items.first(where: { id($0) == u }) { return hit }
        if let hit = items.first(where: { name($0).trimmingCharacters(in: .whitespaces).lowercased() == q }) { return hit }
        return items.first { name($0).lowercased().hasPrefix(q) }
    }

    /// The live presentation's own spelling of a group name.
    private static func groupName(_ q: String) -> String? {
        let live = Live.shared
        guard let pid = live.slide?.presentationID ?? live.focusPresentationID,
              let p = Store.shared.presentation(pid) else { return nil }
        return find(p.groups, q, name: \.name, id: \.id)?.name
    }

    private static func presentation(_ rest: String) -> [Action] {
        let all = Store.shared.presentations
        let words = rest.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var number: Int? = nil
        var trimmed = rest
        if words.count > 1, let n = Int(words.last!), n >= 1 {
            number = n
            trimmed = words.dropLast().joined(separator: " ")
        }
        let exact = { (q: String) in all.first { $0.name.lowercased() == q.lowercased() } }
        var hit: Presentation? = exact(rest)
        var slide = 1
        if hit == nil, number != nil, let h = exact(trimmed) { hit = h; slide = number! }
        if hit == nil, let h = find(all, rest, name: \.name, id: \.id) { hit = h }
        if hit == nil, number != nil, let h = find(all, trimmed, name: \.name, id: \.id) { hit = h; slide = number! }
        guard let p = hit, slide <= max(1, p.ordered().count) else { return [] }
        return [.triggerSlide(presentation: p.id, index: slide - 1)]
    }

    /// message <name> key=value;key=value, or message <name> <value> for a
    /// message with one token.
    private static func message(_ rest: String) -> [Action] {
        let defs = Store.shared.show.messages
        let lower = rest.lowercased()
        var def: MessageDef? = nil
        for d in defs {
            let n = d.name.lowercased()
            guard !n.isEmpty, lower == n || lower.hasPrefix(n + " ") else { continue }
            if def == nil || n.count > def!.name.count { def = d }
        }
        var argText = ""
        if let d = def {
            argText = String(rest.dropFirst(d.name.count))
        } else if let eq = rest.firstIndex(of: "=") {
            let before = rest[..<eq]
            let cut = before.lastIndex(where: \.isWhitespace) ?? before.startIndex
            def = find(defs, String(rest[..<cut]), name: \.name, id: \.id)
            argText = String(rest[cut...])
        } else {
            def = find(defs, rest, name: \.name, id: \.id)
        }
        guard let def else { return [] }
        var values: [String: String] = [:]
        let tokens = def.tokens
        let args = argText.trimmingCharacters(in: .whitespaces)
        if !args.isEmpty {
            if args.contains("=") {
                for pair in args.split(whereSeparator: { $0 == ";" || $0 == "|" || $0 == "&" }) {
                    let kv = pair.split(separator: "=", maxSplits: 1).map {
                        $0.trimmingCharacters(in: .whitespaces)
                    }
                    guard kv.count == 2, !kv[0].isEmpty else { continue }
                    let key = tokens.first { $0.caseInsensitiveCompare(kv[0]) == .orderedSame } ?? kv[0]
                    values[key] = kv[1]
                }
            } else if let only = tokens.first {
                values[only] = args
            }
        }
        return [.showMessage(def.id, values)]
    }
}

/// The path every incoming line of text takes: a text mapping first, then
/// the command parser.
@MainActor
enum TextCommand {
    /// Ways in from the network. Their commands can't put this Mac's other windows or its cameras on a screen:
    /// that would let anyone who can reach the port show the operator's mail or files to the room (security
    /// review). The operator still can, from Setup, a macro or the assistant.
    static let networkSources: Set<String> = ["TCP", "UDP", "OSC", "HTTP", "RossTalk", "Playback"]

    /// Puts another app's window or a camera on a layer. Judged on what a command does, not how it's
    /// worded, so "go to camera", a media bin item that is a window, or a canvas command are refused alike.
    static func capturesThisMac(_ a: Action) -> Bool {
        switch a {
        case .playMedia(let m): return m.kind == .window || m.kind == .camera
        case .canvasMedia(_, let m): return m.map { $0.kind == .window || $0.kind == .camera } ?? false
        default: return false
        }
    }

    @discardableResult
    static func run(_ line: String, source: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        let fromNetwork = networkSources.contains(source)
        // A text mapping is the operator's own (Setup), so it may show what it was set up to show.
        if ControlRouter.handle(.text(t), source: source) { ControlServices.shared.note(t, source: source, ok: true); return true }
        let actions = CommandParser.parse(t)
        if fromNetwork, actions.contains(where: capturesThisMac) {
            ControlServices.shared.note(t, source: source, ok: false)
            Live.shared.log("\(source): windows and cameras go on screen only from this Mac (or a macro set up here)")
            return false
        }
        ControlServices.shared.note(t, source: source, ok: !actions.isEmpty)
        guard !actions.isEmpty else {
            Live.shared.log("\(source): unknown command \"\(t)\"")
            return false
        }
        for a in actions { Live.shared.perform(a, source: source) }
        return true
    }
}
