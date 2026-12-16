import SwiftUI

/// The switch for the CueStack panel, along the bottom of the left column.
struct CueStackBar: View {
    @Bindable var ui = UIState.shared
    var link = CueStackLink.shared

    var body: some View {
        HStack(spacing: 8) {
            Circle().fill(dot).frame(width: 6, height: 6)
            Caps("Churchfront Cues", color: Signal.inkMuted)
            if ui.cueStackPanel, !link.show.isEmpty {
                Text(link.show).font(Signal.sans(12, .semibold)).foregroundStyle(Signal.ink).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if ui.cueStackPanel, link.status == .connected {
                Button { link.reveal() } label: { Image(systemName: "macwindow").font(.system(size: 11)).foregroundStyle(Signal.inkMuted) }
                    .buttonStyle(.plain).help("Open Churchfront Cues' own window, to edit the show")
            }
            if ui.cueStackPanel, link.status == .connected || link.status == .noShow {
                Button { link.quit() } label: { Image(systemName: "power").font(.system(size: 11, weight: .semibold)).foregroundStyle(Signal.inkMuted) }
                    .buttonStyle(.plain).help("Quit Churchfront Cues (it asks first, and offers to save)")
            }
            SignalSwitch(label: "", isOn: $ui.cueStackPanel).help(ui.cueStackPanel ? "Hide the Churchfront Cues panel" : "Show Churchfront Cues' cue lists here")
        }
        .padding(.horizontal, 16).frame(height: 36)
        .background(Signal.surfaceHeader)
        .overlay(alignment: .top) { Hairline() }
    }

    private var dot: Color {
        switch link.status {
        case .connected: Signal.success
        case .noShow, .starting: Signal.warning
        case .notRunning: Signal.inkSubtle
        }
    }
}

/// CueStack's open show, run from here: what is next, GO, the transport,
/// and the cue list. Click a cue to make it next; right-click to start or stop
/// it. CueStack keeps running in the background; building and editing the show
/// happens in CueStack itself.
struct CueStackPanel: View {
    var link = CueStackLink.shared

    var body: some View {
        VStack(spacing: 0) {
            CueStackBar()
            switch link.status {
            case .connected: connected
            case .noShow: notice("Churchfront Cues is running with no show open.", button: ("Open Churchfront Cues", { link.reveal() }))
            case .starting: notice("Starting Churchfront Cues…", button: nil)
            case .notRunning:
                notice(CueStackLink.appURL == nil ? "Churchfront Cues isn't installed on this Mac." : "Churchfront Cues isn't running.",
                       button: CueStackLink.appURL == nil ? nil : ("Start Churchfront Cues", { link.launch() }),
                       detail: "It opens with its last show, in the background: no window, no Dock icon.")
            }
        }
        .background(Signal.surface)
        .onAppear { link.attach() }
        .onDisappear { link.detach() }
    }

    private func notice(_ text: String, button: (String, () -> Void)?, detail: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(text).font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
            if let detail { Text(detail).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).fixedSize(horizontal: false, vertical: true) }
            if let button { PillButton(title: button.0, action: button.1) }
            if let e = link.lastError { Text(e).font(Signal.sans(11)).foregroundStyle(Signal.warning) }
            Spacer(minLength: 0)
        }
        .padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    // MARK: Connected

    private var connected: some View {
        VStack(spacing: 0) {
            standby.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 8)
            Hairline()
            cueList
        }
    }

    private var nextCue: CueStackLink.Cue? { link.cues.first { $0.id == link.nextID } }
    private var currentCue: CueStackLink.Cue? { link.cues.first { $0.id == link.currentID } }

    private func standbyLine(_ title: String, _ color: Color, _ cue: CueStackLink.Cue?, empty: String, clear: (() -> Void)?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            CueStackTag(text: title, color: color, clear: clear)
            Text(cue.map { label($0) } ?? empty)
                .font(Signal.sans(13, .semibold)).foregroundStyle(cue == nil ? Signal.inkSubtle : Signal.ink)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var standby: some View {
        VStack(alignment: .leading, spacing: 8) {
            if link.lists.count > 1 {
                Menu {
                    Button("Follow Churchfront Cues") { link.chosenList = nil }
                    Divider()
                    ForEach(link.lists) { l in Button(l.name) { link.chosenList = l.id } }
                } label: {
                    HStack(spacing: 5) {
                        Caps("List")
                        Text(link.lists.first { $0.id == link.listID }?.name ?? "").font(Signal.sans(12, .semibold)).lineLimit(1)
                        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Signal.inkMuted)
                    }
                }
                .menuStyle(.button).buttonStyle(.plain).fixedSize()
                .help("Which Churchfront Cues cue list to show here. Follow Churchfront Cues shows the one open there.")
            }
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 6) {
                    standbyLine("Current", CueStackTag.current, currentCue, empty: "Nothing yet", clear: currentCue == nil ? nil : { link.clearCurrent() })
                    standbyLine("Next", CueStackTag.next, nextCue, empty: "Nothing on standby", clear: nil)
                }
                Spacer(minLength: 4)
                CueStackGoButton(flashing: link.goFlashing, enabled: link.nextID != nil) { link.go() }
            }
            HStack(spacing: 6) {
                transport("Stop all", "stop.fill") { link.stopAll() }
                transport("Pause all", "pause.fill") { link.pauseAll() }
                transport("Resume", "play.fill") { link.resumeAll() }
            }
            if let e = link.lastError { Text(e).font(Signal.sans(11)).foregroundStyle(Signal.warning) }
        }
    }

    /// Small enough that all three fit the column at its narrowest.
    private func transport(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon).font(.system(size: 8))
                Text(title).font(Signal.sans(11, .semibold)).lineLimit(1).fixedSize()
            }
            .foregroundStyle(Signal.inkMuted)
            .frame(maxWidth: .infinity).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.line))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(title) in Churchfront Cues")
    }

    private func label(_ c: CueStackLink.Cue) -> String { c.number.isEmpty ? c.name : "\(c.number) · \(c.name)" }

    private var cueList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(link.cues) { c in
                        CueStackRow(cue: c, isNext: c.id == link.nextID, isCurrent: c.id == link.currentID, run: link.runs[c.id],
                                    clearCurrent: { link.clearCurrent() })
                            .id(c.id)
                            .onTapGesture { link.setNext(c.id) }
                            .contextMenu {
                                Button("Start now") { link.start(c.id) }
                                Button("Stop") { link.stop(c.id) }.disabled(link.runs[c.id] == nil)
                                Button("Set as next") { link.setNext(c.id) }
                            }
                    }
                }
                .padding(.vertical, 4)
            }
            .onChange(of: link.nextID) { _, id in
                if let id { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) } }
            }
        }
    }
}

/// CueStack's CURRENT and NEXT tags and colors, as in its show mode.
struct CueStackTag: View {
    static let next = Signal.hex("#EF4136")        // CueStack T.next
    static let current = Signal.hex("#6CCB6A")     // CueStack T.current, and the GO flash
    var text: String
    var color: Color
    var clear: (() -> Void)? = nil
    var body: some View {
        HStack(spacing: 4) {
            Text(text.uppercased()).font(Signal.sans(10, .bold)).tracking(10 * 0.14).foregroundStyle(Signal.onAction)
            if let clear {
                Button(action: clear) { Image(systemName: "xmark").font(.system(size: 7, weight: .bold)).foregroundStyle(Signal.onAction) }
                    .buttonStyle(.plain).help("Clear current")
            }
        }
        .padding(.horizontal, 5).padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(color))
        .fixedSize()
    }
}

/// GO as CueStack draws it: a pill that flashes green for half a second.
struct CueStackGoButton: View {
    var flashing: Bool
    var enabled: Bool
    var action: () -> Void
    @State private var hovering = false
    var body: some View {
        Button(action: action) {
            Text("GO").font(Signal.sans(18, .bold)).tracking(18 * 0.09)
                .foregroundStyle(Signal.onAction)
                .frame(width: 92, height: 44)
                .background(Capsule().fill(flashing ? CueStackTag.current : (hovering ? Signal.actionHover : Signal.action)))
                .animation(.easeOut(duration: 0.12), value: flashing)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .onHover { hovering = $0 }
        .help("GO in Churchfront Cues: fires the cue on standby")
    }
}

struct CueStackRow: View {
    var cue: CueStackLink.Cue
    var isNext: Bool
    var isCurrent: Bool
    var run: CueStackLink.Run?
    var clearCurrent: () -> Void = {}

    var body: some View {
        let current = isCurrent && !isNext
        HStack(spacing: 8) {
            Rectangle().fill(cue.color.map(Signal.hex) ?? .clear).frame(width: 3)
            Image(systemName: isNext ? "play.fill" : (run != nil ? (run!.paused ? "pause.fill" : "circle.fill") : (cue.group ? "folder" : "")))
                .font(.system(size: isNext ? 9 : 7, weight: .bold))
                .foregroundStyle(isNext ? CueStackTag.next : (run != nil ? Signal.success : Signal.inkSubtle))
                .frame(width: 10)
            Text(cue.number).font(Signal.mono(11, .medium)).foregroundStyle(Signal.inkSubtle).frame(width: 30, alignment: .leading)
            HStack(spacing: 5) {
                if isNext { CueStackTag(text: "Next", color: CueStackTag.next) }
                else if current { CueStackTag(text: "Current", color: CueStackTag.current, clear: clearCurrent) }
                Text(cue.name).font(Signal.sans(12, isNext || current ? .semibold : .regular))
                    .foregroundStyle(cue.armed ? (isNext || current || run != nil ? Signal.ink : Signal.inkMuted) : Signal.inkSubtle)
                    .strikethrough(!cue.armed)
                    .lineLimit(1)
            }
            .padding(.leading, CGFloat(cue.depth) * 12)
            Spacer(minLength: 0)
        }
        .padding(.trailing, 10).frame(height: 28)
        .background(alignment: .leading) {
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    if let c = cue.color { Signal.hex(c).opacity(0.10) }
                    if current { CueStackTag.current.opacity(0.22) }
                    if isNext { CueStackTag.next.opacity(0.22) }
                    if let run {
                        // Every frame while running, as CueStack draws its own bars.
                        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: run.paused)) { _ in
                            if let p = run.progress(at: ProcessInfo.processInfo.systemUptime) {
                                Rectangle().fill(Signal.success.opacity(0.18)).frame(width: g.size.width * p)
                            }
                        }
                    }
                }
            }
        }
        .overlay(alignment: .leading) {
            if isNext { CueStackTag.next.frame(width: 4).padding(.leading, 3) }
            else if current { CueStackTag.current.frame(width: 4).padding(.leading, 3) }
        }
        .overlay {
            if isNext { Rectangle().strokeBorder(CueStackTag.next.opacity(0.7), lineWidth: 1) }
            else if current { Rectangle().strokeBorder(CueStackTag.current.opacity(0.7), lineWidth: 1) }
        }
        .contentShape(Rectangle())
        .help(cue.armed ? "Click to make this next. Right-click to start or stop it." : "Disarmed in Churchfront Cues")
    }
}
