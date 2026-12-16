import Foundation

/// What Show mode does with one part of the operator window.
enum GateState: String, Codable, CaseIterable {
    case open, locked, hidden

    var title: String {
        switch self {
        case .open: "Open"
        case .locked: "Locked"
        case .hidden: "Hidden"
        }
    }
    var icon: String {
        switch self {
        case .open: "eye"
        case .locked: "lock.fill"
        case .hidden: "eye.slash"
        }
    }
}

/// The parts of the operator window Show mode can leave open, lock or hide
///. Each is an action or a place, and a lock covers every way to do it:
/// buttons, menus and keys. Next, Previous and Clear all are never here: they
/// always work. Remote control (CueStack, Stream Decks, OSC, MIDI) is never
/// gated; the profile protects the operator window from a mis-click.
enum ShowGate: String, Codable, CaseIterable, Identifiable {
    // Left column
    case serviceTab, switchPlaylist, editPlaylist, libraryTab, editLibrary, ask
    // Toolbar
    case lookMenu, screensButton, outputsSwitch, layerClears
    // Center
    case monitors, fireSlides, editSlides, bottomDock
    // Inspector
    case outputPreviews, timers, messages, overlays, macros, stage, sync, record

    var id: String { rawValue }

    var title: String {
        switch self {
        case .serviceTab: "Service tab"
        case .switchPlaylist: "Switch playlist"
        case .editPlaylist: "Edit the service"
        case .libraryTab: "Library tab"
        case .editLibrary: "Edit the library"
        case .ask: "Ask tab"
        case .lookMenu: "Look menu"
        case .screensButton: "Screens button"
        case .outputsSwitch: "Outputs switch"
        case .layerClears: "Layer clears"
        case .monitors: "Monitors"
        case .fireSlides: "Fire slides"
        case .editSlides: "Edit slides"
        case .bottomDock: "Service, media and audio"
        case .outputPreviews: "Output previews"
        case .timers: "Timers"
        case .messages: "Messages"
        case .overlays: "Overlays"
        case .macros: "Macros"
        case .stage: "Stage"
        case .sync: "Sync"
        case .record: "Record"
        }
    }

    /// What a lock stops, for the help text.
    var detail: String {
        switch self {
        case .switchPlaylist: "choosing another playlist, here or in the Library"
        case .editPlaylist: "adding, removing, reordering and renaming service items"
        case .editLibrary: "new, import, delete, duplicate, change type and default themes"
        case .fireSlides: "clicking a slide to put it on screen"
        case .editSlides: "editing, pasting, duplicating, deleting and dropping onto slides"
        case .layerClears: "clearing one layer at a time (Clear all always works)"
        default: title.lowercased()
        }
    }

    /// The states this one can take. Places that only show or don't have no
    /// lock; actions have no hidden (their controls stay where people learned them).
    var states: [GateState] {
        switch self {
        case .serviceTab, .libraryTab, .ask, .screensButton, .monitors, .bottomDock, .outputPreviews: [.open, .hidden]
        case .editPlaylist, .editLibrary, .fireSlides, .editSlides: [.open, .locked]
        default: [.open, .locked, .hidden]
        }
    }

    /// Show mode as it stood before it could be changed.
    var standard: GateState {
        switch self {
        case .ask, .lookMenu, .screensButton, .outputsSwitch, .bottomDock,
             .timers, .overlays, .macros, .sync, .record: .hidden
        default: .open
        }
    }

    /// The inspector tool this gate stands for.
    var tool: UIToolName? { UIToolName(rawValue: rawValue) }
}

/// Names shared with `UIState.Tool`, so a tool finds its gate.
enum UIToolName: String { case timers, messages, overlays, macros, stage, sync, record }

/// The church's Show mode, saved in the library's show file: one
/// profile, any operator can switch back to Edit mode.
struct ShowProfile: Codable, Hashable {
    var states: [String: GateState] = [:]   // only what differs from the standard

    func state(_ g: ShowGate) -> GateState {
        let s = states[g.rawValue] ?? g.standard
        return g.states.contains(s) ? s : g.standard
    }

    mutating func set(_ g: ShowGate, _ s: GateState) {
        states[g.rawValue] = s == g.standard ? nil : s
    }

    /// The next state in this gate's cycle.
    func next(_ g: ShowGate) -> GateState {
        let all = g.states
        let i = all.firstIndex(of: state(g)) ?? 0
        return all[(i + 1) % all.count]
    }

    init() {}
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // Lenient: an unknown gate or state from a newer build is dropped, not fatal.
        let raw = (try? c.decode([String: String].self, forKey: .states)) ?? [:]
        states = raw.compactMapValues(GateState.init(rawValue:))
    }
}
