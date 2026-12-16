import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A command dragged onto a slide.
    static let cueScreensCommand = UTType(exportedAs: "com.churchfront.cuescreens.command")
}

/// Anything that can be dragged onto a slide: actions the slide fires
/// when it goes live, or media to put behind it.
struct SlideCommand: Codable, Transferable {
    var title: String
    var actions: [Action] = []
    var media: MediaRef? = nil

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .cueScreensCommand)
        // A picture, video or sound dragged from Finder: a worship background onto a slide.
        ProxyRepresentation(importing: { (url: URL) in
            guard let c = SlideCommand(file: url) else { throw CocoaError(.fileReadUnsupportedScheme) }
            return c
        })
    }


    /// Adds this to a slide: pictures and videos go behind it; everything
    /// else is fired when it goes live (a duplicate isn't added twice).
    func apply(to s: inout Slide) {
        if let m = media {
            var c = m
            c.id = UUID()
            // Audio rides along on its own; pictures, video, cameras and NDI go behind the words.
            if m.kind == .audio { s.audio = c } else { s.media = c }
        }
        for a in actions where !s.actions.contains(a) { s.actions.append(a) }
    }
}

extension SlideCommand {
    /// A file from Finder as media for a slide, or nil when it is not a picture, video or sound.
    init?(file url: URL) {
        guard url.isFileURL, let m = MediaRef.from(url: url) else { return nil }
        self.init(title: url.lastPathComponent, media: m)
    }
}

@MainActor
extension Store {
    /// Applies dropped commands to one slide of a presentation, found by its id.
    @discardableResult
    func drop(_ items: [SlideCommand], onSlide slideID: UUID, in presentationID: UUID) -> Bool {
        guard !items.isEmpty, var p = presentation(presentationID) else { return false }
        for gi in p.groups.indices {
            if let si = p.groups[gi].slides.firstIndex(where: { $0.id == slideID }) {
                for item in items { item.apply(to: &p.groups[gi].slides[si]) }
                update(p)
                // A file dropped from Finder also lands in the media bin, ready for the next slide.
                let files = items.compactMap(\.media).filter { m in [.image, .video, .audio].contains(m.kind) && !show.media.contains { $0.path == m.path } }
                if !files.isEmpty { editShow { s in for m in files where !s.media.contains(where: { $0.path == m.path }) { s.media.append(m) } } }
                Live.shared.log("Added \(items.map(\.title).joined(separator: ", ")) to slide \(si + 1) of \(p.name)")
                return true
            }
        }
        return false
    }

    /// Changes one slide in place.
    func editSlide(_ slideID: UUID, in presentationID: UUID, _ body: (inout Slide) -> Void) {
        guard var p = presentation(presentationID) else { return }
        for gi in p.groups.indices {
            if let si = p.groups[gi].slides.firstIndex(where: { $0.id == slideID }) {
                body(&p.groups[gi].slides[si])
                update(p)
                return
            }
        }
    }
}

@MainActor
extension View {
    /// Makes this draggable onto a slide.
    func slideCommand(_ c: SlideCommand) -> some View {
        draggable(c) { CommandChip(title: c.title, icon: CommandChip.icon(for: c)) }
    }

    /// A slide that takes dropped commands, lit while one hovers over it.
    func takesCommands(slide slideID: UUID, in presentationID: UUID, targeted: Binding<Bool>) -> some View {
        dropDestination(for: SlideCommand.self) { items, _ in
            guard UIState.shared.allows(.editSlides) else { return false }
            return Store.shared.drop(items, onSlide: slideID, in: presentationID)
        } isTargeted: { targeted.wrappedValue = $0 }
    }
}

/// The little label shown while dragging, and on a slide for each action.
struct CommandChip: View {
    var title: String
    var icon: String
    var compact = false
    var tint: Color = Signal.accent

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: compact ? 8 : 10, weight: .bold))
            if !compact { Text(title).font(Signal.sans(11, .semibold)).lineLimit(1) }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, compact ? 4 : 8).frame(height: compact ? 16 : 24)
        .background(Capsule().fill(tint.opacity(0.95)))
    }

    /// The chip's colour for an action: its kind's, from the show (set_object setting actionColors) or the default.
    @MainActor static func tint(for a: Action) -> Color {
        let k = a.category
        return (Store.shared.show.actionColors[k.rawValue] ?? k.defaultColor).color
    }

    static func icon(for c: SlideCommand) -> String {
        if let m = c.media { return m.kind == .audio ? "music.note" : (m.kind == .video ? "film" : "photo") }
        return c.actions.first.map(icon(for:)) ?? "bolt.fill"
    }

    static func icon(for a: Action) -> String {
        switch a {
        case .startTimer, .stopTimer, .resetTimer: "timer"
        case .macro: "bolt.fill"
        case .toggleProp: "square.on.square"
        case .showMessage, .hideMessage: "text.bubble"
        case .stageMessage, .hideStageMessage: "person.wave.2"
        case .setLook: "rectangle.3.group"
        case .setStageLayout: "music.mic"
        case .playMedia(let m): m.kind == .audio ? "music.note" : "film"
        case .canvasMedia: "rectangle.split.3x1"
        case .spanCanvas: "rectangle.3.group"
        case .playAudioPlaylist, .nextTrack, .stopAudio: "music.note.list"
        case .clearAll, .clear, .clearToLogo: "xmark.circle"
        case .next, .previous, .nextItem, .previousItem, .triggerSlide, .triggerPlaylistItem, .triggerGroup: "arrow.right.circle"
        case .pauseMedia, .resumeMedia: "playpause"
        case .wait: "hourglass"
        case .showMode: "rectangle.compress.vertical"
        case .sendMIDI: "pianokeys"
        case .sendTCP, .sendUDP, .sendOSC, .sendRossTalk, .http: "network"
        }
    }
}

extension Action {
    /// The title with the name of what it acts on: "Start timer Countdown".
    @MainActor var named: String {
        let s = Store.shared.show
        switch self {
        case .startTimer(let id): return "Start " + (s.timers.first { $0.id == id }?.name ?? "timer")
        case .stopTimer(let id): return "Stop " + (s.timers.first { $0.id == id }?.name ?? "timer")
        case .resetTimer(let id): return "Reset " + (s.timers.first { $0.id == id }?.name ?? "timer")
        case .macro(let id): return s.macros.first { $0.id == id }?.name ?? "Macro"
        case .toggleProp(let id): return "Overlay " + (s.props.first { $0.id == id }?.name ?? "")
        case .showMessage(let id, _): return "Message " + (s.messages.first { $0.id == id }?.name ?? "")
        case .setLook(let id): return "Look " + (s.looks.first { $0.id == id }?.name ?? "")
        case .setStageLayout(let screen, let id):
            return "Stage " + (s.stageLayouts.first { $0.id == id }?.name ?? "layout") + (screen.flatMap { sid in s.screens.first { $0.id == sid }?.name }.map { " on \($0)" } ?? "")
        case .playAudioPlaylist(let id): return "Music " + (s.audioPlaylists.first { $0.id == id }?.name ?? "")
        default: return title
        }
    }
}

/// The actions a slide fires, as chips on its thumbnail; click one to change
/// or remove it.
struct SlideActionBadges: View {
    var presentationID: UUID
    var slide: Slide
    @State private var open = false

    var body: some View {
        if !slide.actions.isEmpty {
            Button { open.toggle() } label: {
                HStack(spacing: 2) {
                    ForEach(Array(slide.actions.prefix(5).enumerated()), id: \.offset) { _, a in
                        CommandChip(title: "", icon: CommandChip.icon(for: a), compact: true, tint: CommandChip.tint(for: a))
                    }
                    if slide.actions.count > 5 { Text("+\(slide.actions.count - 5)").font(Signal.mono(9)).foregroundStyle(.white) }
                }
            }
            .buttonStyle(.plain)
            .hoverSteps("When this slide goes live", by: slide.cuesBy) { slide.actions }
            .popover(isPresented: $open, arrowEdge: .bottom) {
                SlideActionsList(presentationID: presentationID, slideID: slide.id).padding(12).frame(width: 300)
            }
        }
    }
}

/// The slide's actions in order, each changeable or removable.
struct SlideActionsList: View {
    var presentationID: UUID
    var slideID: UUID
    var store = Store.shared

    private var slide: Slide? {
        store.presentation(presentationID)?.groups.flatMap(\.slides).first { $0.id == slideID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Caps("When this slide goes live")
            if let s = slide {
                ForEach(Array(s.actions.enumerated()), id: \.offset) { i, a in
                    HStack(spacing: 8) {
                        Image(systemName: CommandChip.icon(for: a)).font(.system(size: 11)).foregroundStyle(CommandChip.tint(for: a)).frame(width: 16)
                        timerKind(a, at: i) ?? AnyView(Text(a.named).font(Signal.sans(12)).lineLimit(1))
                        Spacer()
                        Button { edit { $0.actions.remove(at: i) } } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                            .buttonStyle(.plain).foregroundStyle(Signal.inkSubtle).help("Remove")
                    }
                }
                if s.actions.count > 1 {
                    Text("They run in this order. Reorder them in the editor.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                }
            }
        }
    }

    /// A timer action gets Start, Stop and Reset to choose from.
    private func timerKind(_ a: Action, at i: Int) -> AnyView? {
        let id: UUID
        switch a {
        case .startTimer(let t), .stopTimer(let t), .resetTimer(let t): id = t
        default: return nil
        }
        let name = store.show.timers.first { $0.id == id }?.name ?? "Timer"
        let kind: Int = { if case .startTimer = a { return 0 }; if case .stopTimer = a { return 1 }; return 2 }()
        return AnyView(HStack(spacing: 6) {
            Picker("", selection: Binding(get: { kind }, set: { k in
                edit { $0.actions[i] = k == 0 ? .startTimer(id) : (k == 1 ? .stopTimer(id) : .resetTimer(id)) }
            })) {
                Text("Start").tag(0); Text("Stop").tag(1); Text("Reset").tag(2)
            }
            .labelsHidden().fixedSize()
            .help("What this slide does to the timer when it goes live")
            Text(name).font(Signal.sans(12)).lineLimit(1)
        })
    }

    private func edit(_ body: (inout Slide) -> Void) { store.editSlide(slideID, in: presentationID, body) }
}

/// Every command that isn't a timer, macro, overlay or the like, ready to
/// drag onto a slide (the Commands section of the Macros tab).
struct CommandPalette: View {
    static let commands: [(String, Action)] = [
        ("Next slide", .next), ("Previous slide", .previous),
        ("Next playlist item", .nextItem), ("Previous playlist item", .previousItem),
        ("Clear all", .clearAll), ("Clear to logo", .clearToLogo),
        ("Clear slide", .clear(.slide)), ("Clear media", .clear(.media)),
        ("Clear overlays", .clear(.props)), ("Clear announcements", .clear(.announcements)),
        ("Hide message", .hideMessage), ("Hide stage message", .hideStageMessage),
        ("Pause media", .pauseMedia), ("Resume media", .resumeMedia),
        ("Next music track", .nextTrack), ("Stop music", .stopAudio),
    ]

    var body: some View {
        // Wide enough for the longest name in two columns; at the narrowest a
        // name wraps to a second line rather than being cut short.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 6)], spacing: 6) {
            ForEach(Self.commands, id: \.0) { title, action in
                HStack(spacing: 6) {
                    Image(systemName: CommandChip.icon(for: action)).font(.system(size: 10)).foregroundStyle(Signal.accent)
                    Text(title).font(Signal.sans(11, .semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8).padding(.vertical, 4).frame(minHeight: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(Brand.raised))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { Live.shared.perform(action) }
                .slideCommand(SlideCommand(title: title, actions: [action]))
                .help("Drag onto a slide. Double-click to run it now.")
            }
        }
    }
}

/// Slide actions sorted into kinds, so their chips on the thumbnails can be told apart by colour.
enum ActionCategory: String, CaseIterable {
    case screens, clear, media, music, timer, overlay, navigate, macro, control

    var title: String {
        switch self {
        case .screens: "Looks, stage and canvases"
        case .clear: "Clears"
        case .media: "Video and media"
        case .music: "Music and audio"
        case .timer: "Timers"
        case .overlay: "Overlays and messages"
        case .navigate: "Slides and waits"
        case .macro: "Macros"
        case .control: "MIDI and network"
        }
    }

    var defaultColor: RGBA {
        switch self {
        case .screens: RGBA(hex: "#9B7BE0")!
        case .clear: RGBA(hex: "#E8524A")!
        case .media: RGBA(hex: "#3E8EDB")!
        case .music: RGBA(hex: "#3FAE6A")!
        case .timer: RGBA(hex: "#D9922E")!
        case .overlay: RGBA(hex: "#24A89A")!
        case .navigate: RGBA(hex: "#7C828C")!
        case .macro: RGBA(hex: "#E6782E")!
        case .control: RGBA(hex: "#D45C9E")!
        }
    }
}

extension Action {
    var category: ActionCategory {
        switch self {
        case .setLook, .setStageLayout, .canvasMedia, .spanCanvas, .showMode: .screens
        case .clearAll, .clear, .clearToLogo: .clear
        case .playMedia(let m): m.kind == .audio ? .music : .media
        case .pauseMedia, .resumeMedia: .media
        case .playAudioPlaylist, .nextTrack, .stopAudio: .music
        case .startTimer, .stopTimer, .resetTimer: .timer
        case .toggleProp, .showMessage, .hideMessage, .stageMessage, .hideStageMessage: .overlay
        case .next, .previous, .nextItem, .previousItem, .triggerSlide, .triggerPlaylistItem, .triggerGroup, .wait: .navigate
        case .macro: .macro
        case .sendMIDI, .sendTCP, .sendUDP, .sendOSC, .sendRossTalk, .http: .control
        }
    }
}
