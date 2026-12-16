import SwiftUI
import UniformTypeIdentifiers

// MARK: - Steps in words

/// What an action is about, as a short tag (LOOK, LIGHTS, LED) and a plain sentence, so a slide's cues and a
/// macro's steps read like a run sheet. Shared by Edit mode's slide panel and macro editor, and by the hover
/// previews in Show mode.
extension Action {
    @MainActor var stepTag: String {
        if isLighting { return "Lights" }
        switch self {
        case .setLook: return "Look"
        case .setStageLayout, .stageMessage, .hideStageMessage: return "Stage"
        case .canvasMedia, .spanCanvas: return "Screens"
        case .playMedia(let m): return m.kind == .audio ? "Audio" : "Media"
        case .pauseMedia, .resumeMedia: return "Media"
        case .playAudioPlaylist, .nextTrack, .stopAudio: return "Music"
        case .startTimer, .stopTimer, .resetTimer: return "Timer"
        case .toggleProp: return "Overlay"
        case .showMessage, .hideMessage: return "Message"
        case .clearAll, .clear, .clearToLogo: return "Clear"
        case .wait: return "Wait"
        case .macro: return "Macro"
        case .next, .previous, .nextItem, .previousItem, .triggerSlide, .triggerPlaylistItem, .triggerGroup: return "Slides"
        case .showMode: return "Mode"
        case .sendMIDI: return "MIDI"
        case .sendTCP, .sendUDP, .sendOSC, .sendRossTalk, .http: return "Send"
        }
    }

    /// A lighting cue: a "Lights: ..." macro, or a Lightkey OSC cue.
    @MainActor var isLighting: Bool {
        switch self {
        case .macro(let id): return Store.shared.show.macros.first { $0.id == id }?.name.lowercased().hasPrefix("lights") ?? false
        case .sendOSC(_, let port, _, _): return port == Lightkey.port
        default: return false
        }
    }

    @MainActor var sentence: String {
        let s = Store.shared.show
        func canvasName(_ id: UUID) -> String { s.canvases.first { $0.id == id }?.name ?? "A canvas" }
        switch self {
        case .setLook(let id): return "Every screen to the \(s.looks.first { $0.id == id }?.name ?? "chosen") look"
        case .setStageLayout(let screen, let id):
            let where_ = screen.flatMap { sid in s.screens.first { $0.id == sid }?.name } ?? "Stage"
            return "\(where_) shows the \(s.stageLayouts.first { $0.id == id }?.name ?? "chosen") layout"
        case .canvasMedia(let c, let m):
            if let m { return "\(canvasName(c)) plays \(m.name)" + (m.loop ? ", looping" : "") }
            return "\(canvasName(c)) goes back to the main media"
        case .spanCanvas(let c, let on):
            return on == false ? "\(canvasName(c)): each screen its own media" : "\(canvasName(c)): media across its screens"
        case .playMedia(let m): return "Play \(m.name)" + (m.loop ? ", looping" : "")
        case .playAudioPlaylist(let id): return "Play the \(s.audioPlaylists.first { $0.id == id }?.name ?? "chosen") music"
        case .stopAudio: return "Fade out the music"
        case .nextTrack: return "Skip to the next song in the music"
        case .clear(let l): return "Clear the \(l.title.lowercased()) layer"
        case .clearAll: return "Clear every layer"
        case .clearToLogo: return "Clear to the logo"
        case .wait(let t): return "Wait \(t == t.rounded() ? String(Int(t)) : String(format: "%.1f", t)) s"
        case .stageMessage(let m): return "Stage message: \(m)"
        case .triggerSlide(let pid, let i):
            return "\(Store.shared.presentation(pid)?.name ?? "A presentation"), slide \(i + 1) goes up"
        case .triggerPlaylistItem(let pl, let item, let i):
            guard let list = Store.shared.playlist(pl), list.items.indices.contains(item) else { return named }
            if case .presentation(let pid) = list.items[item].kind, let p = Store.shared.presentation(pid) { return "\(p.name), slide \(i + 1) goes up" }
            return named
        case .triggerGroup(let g): return "Jump to \(g)"
        default: return named
        }
    }
}

/// "Set up by AI" or "Set up by you", from a slide's `cuesBy` or a macro's `stepsBy`.
struct ByBadge: View {
    var by: String?
    var body: some View {
        if let by {
            let ai = by == "ai"
            HStack(spacing: 4) {
                Image(systemName: ai ? "sparkles" : "person.fill").font(.system(size: 9, weight: .semibold))
                Text(ai ? "Set up by AI" : "Set up by you").font(Signal.sans(10, .bold)).tracking(0.6).textCase(.uppercase)
            }
            .foregroundStyle(ai ? Signal.accent : Signal.inkMuted)
            .padding(.horizontal, 6).frame(height: 18)
            .background(RoundedRectangle(cornerRadius: Signal.rXS).fill(ai ? Signal.accentSoft : Signal.surfaceRaised))
            .help(ai ? "Claude set these up through the Churchfront Screens connector. Change anything; it becomes yours."
                     : "Someone at this Mac set these up")
        }
    }
}

/// The tag in front of a step: its kind, in its category's colour.
struct StepTag: View {
    var action: Action
    var body: some View {
        Text(action.stepTag.uppercased())
            .font(Signal.mono(9, .bold)).tracking(0.6)
            .foregroundStyle(CommandChip.tint(for: action))
            .frame(width: 58, height: 18)
            .background(RoundedRectangle(cornerRadius: Signal.rXS).fill(CommandChip.tint(for: action).opacity(0.16)))
    }
}

// MARK: - The list

/// A list of steps, in order: a slide's cues or a macro's steps. Each reads as a sentence; click to change it,
/// drag the handle to reorder, x to remove. "Add a step" offers what the show has, by kind.
struct StepList: View {
    @Binding var actions: [Action]
    var numbered = true
    var empty = "Nothing yet."
    var excludeMacro: UUID? = nil
    @State private var editing: Int?
    @State private var dropTarget: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if actions.isEmpty {
                Text(empty).font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.line, style: StrokeStyle(lineWidth: 1, dash: [4])))
            }
            ForEach(Array(actions.enumerated()), id: \.offset) { i, a in
                row(i, a)
                    .overlay(alignment: .top) { if dropTarget == i { Rectangle().fill(Signal.accent).frame(height: 2) } }
                    .onDrop(of: [.plainText], isTargeted: Binding(get: { dropTarget == i }, set: { dropTarget = $0 ? i : (dropTarget == i ? nil : dropTarget) })) { items in
                        move(items, to: i)
                    }
            }
            AddStepMenu(excludeMacro: excludeMacro) { actions.append($0) }
                .padding(.top, 8)
        }
    }

    private func row(_ i: Int, _ a: Action) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal").font(.system(size: 10)).foregroundStyle(Signal.inkSubtle)
                .frame(width: 14, height: 24).contentShape(Rectangle())
                .onDrag { NSItemProvider(object: "step:\(i)" as NSString) }
                .help("Drag to change the order")
            if numbered { Text("\(i + 1)").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle).frame(width: 16, alignment: .trailing) }
            StepTag(action: a)
            Button { editing = i } label: {
                Text(a.sentence).font(Signal.sans(13)).foregroundStyle(Signal.ink).lineLimit(2)
                    .multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Change this step")
            .popover(isPresented: Binding(get: { editing == i }, set: { if !$0 { editing = nil } }), arrowEdge: .leading) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack { StepTag(action: a); Text(a.sentence).font(Signal.sans(12, .semibold)).lineLimit(2) }
                    ActionEditor(action: Binding(get: { actions[safe: i] ?? .next }, set: { if actions.indices.contains(i) { actions[i] = $0 } }))
                    if case .macro(let id) = a {
                        Button("Edit the \(Store.shared.show.macros.first { $0.id == id }?.name ?? "") macro") {
                            editing = nil
                            UIState.shared.macroToEdit = id
                            UIState.shared.editTab = .macros
                        }
                    }
                }
                .padding(14).frame(width: 320)
            }
            Button { actions.remove(at: i) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                .buttonStyle(.plain).foregroundStyle(Signal.inkSubtle).frame(width: 20, height: 20)
                .help("Remove this step")
        }
        .padding(.vertical, 5)
        .overlay(alignment: .bottom) { Rectangle().fill(Signal.line).frame(height: 1) }
    }

    private func move(_ items: [NSItemProvider], to target: Int) -> Bool {
        guard let item = items.first else { return false }
        _ = item.loadObject(ofClass: NSString.self) { obj, _ in
            guard let s = obj as? String, s.hasPrefix("step:"), let from = Int(s.dropFirst(5)) else { return }
            DispatchQueue.main.async {
                guard actions.indices.contains(from), from != target else { return }
                let a = actions.remove(at: from)
                actions.insert(a, at: min(from < target ? target - 1 : target, actions.count))
                dropTarget = nil
            }
        }
        return true
    }
}

/// "Add a step": what the show has, by kind, then every raw command under More.
struct AddStepMenu: View {
    var excludeMacro: UUID? = nil
    var add: (Action) -> Void
    var store = Store.shared

    var body: some View {
        let s = store.show
        Menu {
            if !s.looks.isEmpty { Section("Look") { ForEach(s.looks) { l in Button("Every screen to \(l.name)") { add(.setLook(l.id)) } } } }
            let lights = s.macros.filter { $0.name.lowercased().hasPrefix("lights") && $0.id != excludeMacro }
            if !lights.isEmpty { Menu("Lights") { ForEach(lights) { m in Button(m.name) { add(.macro(m.id)) } } } }
            if !s.canvases.isEmpty || !s.media.isEmpty {
                Menu("Screens and media") {
                    ForEach(s.canvases) { c in
                        Menu("\(c.name) plays…") {
                            ForEach(s.media) { m in Button(m.name) { var r = m; if r.kind == .video { r.loop = true }; add(.canvasMedia(canvas: c.id, media: r)) } }
                        }
                        Button("\(c.name) back to the main media") { add(.canvasMedia(canvas: c.id, media: nil)) }
                    }
                    if !s.media.isEmpty { Menu("Every screen plays…") { ForEach(s.media) { m in Button(m.name) { add(.playMedia(m)) } } } }
                }
            }
            if !s.stageLayouts.isEmpty { Menu("Stage") { ForEach(s.stageLayouts) { l in Button("Stage shows \(l.name)") { add(.setStageLayout(screen: nil, layout: l.id)) } } } }
            Menu("Music") {
                ForEach(s.audioPlaylists) { p in Button("Play \(p.name)") { add(.playAudioPlaylist(p.id)) } }
                Button("Fade out the music") { add(.stopAudio) }
                Button("Next song") { add(.nextTrack) }
            }
            if !s.timers.isEmpty {
                Menu("Timer") { ForEach(s.timers) { t in
                    Button("Start \(t.name)") { add(.startTimer(t.id)) }
                    Button("Reset \(t.name)") { add(.resetTimer(t.id)) }
                    Button("Stop \(t.name)") { add(.stopTimer(t.id)) }
                } }
            }
            if !s.props.isEmpty || !s.messages.isEmpty {
                Menu("Overlay or message") {
                    ForEach(s.props) { p in Button("Overlay \(p.name)") { add(.toggleProp(p.id)) } }
                    ForEach(s.messages) { m in Button("Message \(m.name)") { add(.showMessage(m.id, [:])) } }
                    Button("Hide the message") { add(.hideMessage) }
                }
            }
            Menu("Clear") {
                Button("Clear every layer") { add(.clearAll) }
                Button("Clear to the logo") { add(.clearToLogo) }
                ForEach(Layer.allCases) { l in Button("Clear the \(l.title.lowercased()) layer") { add(.clear(l)) } }
            }
            Button("Wait 1 second") { add(.wait(1)) }
            let others = s.macros.filter { !$0.name.lowercased().hasPrefix("lights") && $0.id != excludeMacro }
            if !others.isEmpty { Menu("Run a macro") { ForEach(others) { m in Button(m.name) { add(.macro(m.id)) } } } }
            Divider()
            AddActionMenu(add: add)
        } label: {
            Label("Add a step", systemImage: "plus").font(Signal.sans(12, .semibold))
        }
        .menuStyle(.button).fixedSize()
        .help("Add something that happens here, by kind")
    }
}

// MARK: - Hover previews (Show mode)

/// A small picture of what a slide or macro will do, for a hover in Show mode: each step as a tag and a
/// sentence, with who set it up.
struct StepsPreview: View {
    var title: String
    var actions: [Action]
    var by: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(title.uppercased()).font(Signal.sans(11, .bold)).tracking(1.2).foregroundStyle(Signal.accent).lineLimit(1)
                Spacer(minLength: 8)
                ByBadge(by: by)
            }
            if actions.isEmpty { Text("Nothing extra happens.").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle) }
            ForEach(Array(actions.prefix(10).enumerated()), id: \.offset) { i, a in
                HStack(spacing: 8) {
                    Text("\(i + 1)").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle).frame(width: 14, alignment: .trailing)
                    StepTag(action: a)
                    Text(a.sentence).font(Signal.sans(12)).foregroundStyle(Signal.ink).lineLimit(2)
                    Spacer(minLength: 0)
                }
            }
            if actions.count > 10 { Text("and \(actions.count - 10) more").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle) }
        }
        .padding(12).frame(width: 340, alignment: .leading)
        .background(Signal.surfaceRaised)
    }
}

/// Shows a StepsPreview after the pointer rests on the view for 0.6 s; leaving closes it.
struct HoverSteps: ViewModifier {
    var title: String
    var actions: () -> [Action]
    var by: String?
    @State private var shown = false
    @State private var task: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                task?.cancel()
                if inside {
                    task = Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 600_000_000)
                        if !Task.isCancelled { shown = true }
                    }
                } else { shown = false }
            }
            .popover(isPresented: $shown, arrowEdge: .bottom) { StepsPreview(title: title, actions: actions(), by: by) }
    }
}

extension View {
    /// A picture of what these steps do, shown after a short hover.
    func hoverSteps(_ title: String, by: String?, _ actions: @escaping () -> [Action]) -> some View {
        modifier(HoverSteps(title: title, actions: actions, by: by))
    }
}
