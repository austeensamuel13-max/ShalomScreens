import SwiftUI

// By the clock. One question: what will happen with nobody pressing a button? A thin strip under the
// toolbar names the next one or two things with live countdowns; it opens a panel that lists everything,
// grouped by how sure it is: running now, next on the clock, armed by a slide, and following another app.
// Programmer gets the same list in its drawer, where each row opens what sets it off.

/// One timed thing, worked out from the show and what is running.
struct ClockItem: Identifiable {
    enum Group: String, CaseIterable { case running = "Running now", next = "Next on the clock", armed = "Armed", following = "Following" }
    enum Kind: String { case countdown = "Countdown", timer = "Timer", loop = "Loop", music = "Music", service = "Service", armed = "Armed", playback = "Playback" }
    enum Control: Hashable { case hold(UUID), resume(UUID), stop(UUID), fire([Action]), skipLoop, nextTrack, fadeMusic }

    var id: String
    var group: Group
    var kind: Kind
    var when: String
    var whenNote: String
    var title: String
    var does: String
    var progress: Double? = nil
    var controls: [(String, Control)] = []
    /// What to open in Programmer: a presentation, or the timers tool.
    var opens: UUID? = nil
    var opensTimers = false

    static func note(_ group: Group) -> String {
        switch group {
        case .running: "going on their own"
        case .next: "set to a time"
        case .armed: "start when a slide goes live"
        case .following: "driven by another app"
        }
    }
    static func tint(_ group: Group) -> Color {
        switch group {
        case .running: Signal.success
        case .next: Signal.accent
        case .armed: Signal.warning
        case .following: Signal.hex("#B8AEF5")
        }
    }
}

@MainActor
enum ClockModel {
    static func items(now: Date = Date()) -> [ClockItem] {
        let store = Store.shared, live = Live.shared, deck = AudioDeck.shared
        var out: [ClockItem] = []

        // Timers that are running, and their cues still to come.
        for t in store.show.timers {
            let run = live.timers[t.id]
            let running = run?.running == true
            let v = live.timerValue(t.id)
            let up = t.kind == .elapsed
            if running {
                let upcoming = up ? t.cues.filter { $0.at > v }.sorted { $0.at < $1.at } : t.cues.filter { $0.at < v }.sorted { $0.at > $1.at }
                let next = upcoming.first.map { "next: " + summary($0.actions) + " at " + Live.format(seconds: $0.at) + (up ? "" : " left") }
                var progress: Double? = nil
                if t.kind == .countdown, t.duration > 0 { progress = max(0, min(1, 1 - v / t.duration)) }
                out.append(ClockItem(id: "t:\(t.id)", group: .running, kind: up ? .timer : .countdown,
                                     when: Live.format(seconds: v), whenNote: up ? "elapsed" : "left", title: t.name,
                                     does: next ?? kindText(t), progress: progress,
                                     controls: [("Hold", .hold(t.id)), ("Stop", .stop(t.id))], opensTimers: true))
                for (n, c) in upcoming.enumerated() {
                    let secs = up ? c.at - v : v - c.at
                    out.append(ClockItem(id: "c:\(t.id):\(n)", group: .next, kind: .countdown,
                                         when: Live.format(seconds: c.at), whenNote: (up ? "on " : "left on ") + t.name,
                                         title: summary(c.actions), does: "In \(Live.format(seconds: secs)), about \(clock(now.addingTimeInterval(secs)))",
                                         controls: [("Fire now", .fire(c.actions))], opensTimers: true))
                }
            } else if (run?.banked ?? 0) > 0 {
                out.append(ClockItem(id: "t:\(t.id)", group: .running, kind: up ? .timer : .countdown,
                                     when: Live.format(seconds: v), whenNote: "held", title: t.name, does: "Held. Its cues wait until it runs again.",
                                     controls: [("Resume", .resume(t.id)), ("Stop", .stop(t.id))], opensTimers: true))
            }
        }

        // Presentations moving on by themselves right now (the announcement loop).
        for (cue, layer) in [(live.announcement, "announcements"), (live.slide, "slides")] {
            guard let cue, let p = store.presentation(cue.presentationID) else { continue }
            let o = p.ordered()
            guard o.contains(where: { $0.slide.autoAdvance != nil }) else { continue }
            let each = o.compactMap(\.slide.autoAdvance)
            let sameLength = Set(each).count == 1
            out.append(ClockItem(id: "l:\(p.id)", group: .running, kind: .loop,
                                 when: "\(cue.index + 1) of \(o.count)", whenNote: layer, title: p.name,
                                 does: (sameLength ? "\(Int(each[0])) s a slide" : "Slides move on by themselves") + (p.loops ? ", looping" : ""),
                                 progress: Double(cue.index + 1) / Double(max(1, o.count)),
                                 controls: [("Skip", .skipLoop)], opens: p.id))
        }

        // Music playing.
        if let m = deck.playing {
            let list = deck.playlistID.flatMap { id in store.show.audioPlaylists.first { $0.id == id } }
            out.append(ClockItem(id: "music", group: .running, kind: .music,
                                 when: Live.format(seconds: max(0, deck.duration - deck.position)), whenNote: "left in track",
                                 title: list?.name ?? m.name, does: "Playing \(m.name)",
                                 progress: deck.duration > 0 ? deck.position / deck.duration : nil,
                                 controls: [("Next", .nextTrack), ("Fade", .fadeMusic)]))
        }

        // The next service time today.
        if let next = ServiceTime.next(after: now, in: store.show.serviceTimes), next.timeIntervalSince(now) < 12 * 3600 {
            out.append(ClockItem(id: "service", group: .next, kind: .service,
                                 when: clock(next), whenNote: "service", title: "Service starts",
                                 does: "Countdowns to the next service end here"))
        }

        // Slides in the open service that start something timed when they go live.
        if let pl = UIState.shared.playlistID.flatMap(store.playlist) ?? store.currentPlaylist {
            var seen = Set<String>()
            for item in pl.items {
                guard case .presentation(let pid) = item.kind, let p = store.presentation(pid) else { continue }
                for ps in p.ordered() {
                    let starts = ps.slide.actions.filter(startsSomethingTimed)
                    guard !starts.isEmpty, seen.insert("\(pid):\(ps.index)").inserted else { continue }
                    out.append(ClockItem(id: "a:\(pid):\(ps.index)", group: .armed, kind: .armed,
                                         when: "Slide \(ps.index + 1)", whenNote: p.name, title: summary(starts),
                                         does: "When \(p.name) slide \(ps.index + 1) goes live", opens: pid))
                }
            }
            // Songs timed for Playback.
            let timed = pl.items.compactMap { item -> Presentation? in
                guard case .presentation(let pid) = item.kind, let p = store.presentation(pid), !p.timeline.isEmpty else { return nil }
                return p
            }
            if !timed.isEmpty {
                let sync = PlaybackSync.shared
                out.append(ClockItem(id: "playback", group: .following, kind: .playback,
                                     when: (sync.peers + sync.directors).isEmpty ? "Waiting" : "Ready", whenNote: "Playback",
                                     title: "Playback moves the slides", does: timed.map(\.name).joined(separator: ", ")))
            }
        }
        return out
    }

    static func startsSomethingTimed(_ a: Action) -> Bool {
        switch a {
        case .startTimer, .playAudioPlaylist: return true
        case .triggerSlide(let pid, _):
            return Store.shared.presentation(pid)?.ordered().contains { $0.slide.autoAdvance != nil } == true
        case .macro(let id):
            return Store.shared.show.macros.first { $0.id == id }?.actions.contains(where: startsSomethingTimed) == true
        default: return false
        }
    }

    static func summary(_ actions: [Action]) -> String {
        actions.isEmpty ? "Nothing" : actions.prefix(3).map(\.named).joined(separator: " · ") + (actions.count > 3 ? " · …" : "")
    }

    static func kindText(_ t: TimerDef) -> String {
        switch t.kind {
        case .countdown: "Counts down \(Live.format(seconds: t.duration))"
        case .countdownToTime, .toNextService: "Counts down to the service"
        case .elapsed: "Counts up"
        }
    }

    static func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    static func run(_ c: ClockItem.Control) {
        let live = Live.shared
        switch c {
        case .hold(let id): live.perform(.stopTimer(id), source: "operator")
        case .resume(let id): live.perform(.startTimer(id), source: "operator")
        case .stop(let id): live.perform(.stopTimer(id), source: "operator"); live.perform(.resetTimer(id), source: "operator")
        case .fire(let actions): for a in actions { live.perform(a, source: "operator") }
        case .skipLoop: live.perform(.next, source: "operator")
        case .nextTrack: live.perform(.nextTrack, source: "operator")
        case .fadeMusic: live.perform(.stopAudio, source: "operator")
        }
    }
}

/// The strip under the toolbar: the next one or two timed things, live. Click to open the full list.
struct ClockStrip: View {
    @Bindable var ui = UIState.shared
    var live = Live.shared

    var body: some View {
        let _ = live.now   // ticks every second
        let items = ClockModel.items()
        let running = items.filter { $0.group == .running }
        let next = items.first { $0.group == .next }
        Button { ui.clockPanel.toggle() } label: {
            HStack(spacing: 12) {
                Image(systemName: "clock").font(.system(size: 12)).foregroundStyle(Signal.accent)
                Text("BY THE CLOCK").font(Signal.sans(10, .bold)).tracking(1.2).foregroundStyle(Signal.accent)
                if running.isEmpty && next == nil {
                    Text("Nothing runs by itself right now").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                }
                ForEach(Array(running.prefix(2).enumerated()), id: \.element.id) { i, item in
                    if i > 0 { Rectangle().fill(Signal.line).frame(width: 1, height: 16) }
                    Text(item.title).font(Signal.sans(12, .semibold)).lineLimit(1)
                    Text(item.when + (item.whenNote == "left" ? " left" : "")).font(Signal.mono(12)).foregroundStyle(Signal.accent)
                    if let p = item.progress {
                        Capsule().fill(Signal.line).frame(width: 64, height: 4)
                            .overlay(alignment: .leading) { Capsule().fill(Signal.accent).frame(width: 64 * p, height: 4) }
                    }
                    if i == 0, let next { Text("next: \(next.title) at \(next.when)").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle).lineLimit(1) }
                }
                if running.isEmpty, let next {
                    Text("Next: \(next.title) at \(next.when)").font(Signal.sans(12)).foregroundStyle(Signal.inkMuted).lineLimit(1)
                }
                Spacer(minLength: 8)
                if !items.isEmpty { Text("\(items.count) timed").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle) }
                Image(systemName: ui.clockPanel ? "chevron.up" : "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Signal.inkSubtle)
            }
            .padding(.horizontal, 14).frame(height: 32)
            .background(ui.clockPanel ? Signal.accentSoft : Signal.bg)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) { Hairline() }
        .help("Everything that happens with nobody pressing a button")
        .popover(isPresented: $ui.clockPanel, arrowEdge: .bottom) {
            ClockPanel().frame(width: 640).frame(maxHeight: 640)
        }
    }
}

/// The full list, grouped. In Operator it runs things (Hold, Skip, Fire now); in Programmer the same rows
/// open what sets them off.
struct ClockPanel: View {
    var live = Live.shared
    var embedded = false

    var body: some View {
        let _ = live.now
        let items = ClockModel.items()
        VStack(alignment: .leading, spacing: 0) {
            if !embedded {
                VStack(alignment: .leading, spacing: 2) {
                    Text("What happens with nobody pressing a button").font(Signal.sans(15, .bold))
                    Text(ServiceTime.next(after: Date(), in: Store.shared.show.serviceTimes).map { "Next service \(ClockModel.clock($0)). Times update live." } ?? "Times update live.")
                        .font(Signal.sans(11)).foregroundStyle(Signal.inkMuted)
                }
                .padding(.horizontal, 16).padding(.vertical, 12)
                Hairline()
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if items.isEmpty {
                        EmptyNote(text: "Nothing runs by the clock yet. Countdowns with cues (at 1:00 left, put up the final minute), slides that move on by themselves, music and Playback-timed songs show here.")
                    }
                    ForEach(ClockItem.Group.allCases, id: \.self) { g in
                        let rows = items.filter { $0.group == g }
                        if !rows.isEmpty {
                            HStack(spacing: 8) {
                                Circle().fill(ClockItem.tint(g)).frame(width: 8, height: 8)
                                Text(g.rawValue.uppercased()).font(Signal.sans(10, .bold)).tracking(1.4)
                                Text(ClockItem.note(g)).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                            }
                            .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 6)
                            ForEach(rows) { ClockRow(item: $0) }
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            if !embedded {
                Hairline()
                Text("Hold pauses a countdown and its cues. Fire now runs a cue straight away. Timing is changed in Edit.")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).padding(.horizontal, 16).padding(.vertical, 10)
            }
        }
        .background(embedded ? Signal.surface : Signal.surfaceRaised)
    }
}

struct ClockRow: View {
    var item: ClockItem
    var ui = UIState.shared

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(item.when).font(Signal.mono(13)).foregroundStyle(Signal.ink)
                Text(item.whenNote).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
            }
            .frame(width: 96, alignment: .leading)
            KindTag(item.kind.rawValue, tint: ClockItem.tint(item.group))
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(Signal.sans(13, .semibold)).lineLimit(1)
                Text(item.does).font(Signal.sans(11)).foregroundStyle(Signal.inkMuted).lineLimit(2)
                if let p = item.progress {
                    GeometryReader { g in
                        Capsule().fill(Signal.surface).overlay(alignment: .leading) { Capsule().fill(Signal.accent).frame(width: g.size.width * p) }
                    }
                    .frame(height: 4)
                }
            }
            Spacer(minLength: 8)
            if ui.mode == .program, item.opens != nil || item.opensTimers {
                Button("Open") {
                    if let id = item.opens { ui.sidebar = .playlists; ui.presentationID = id; ui.inspector = .slide }
                    if item.opensTimers { ui.inspector = .tools; ui.tool = .timers }
                    ui.clockPanel = false
                }
                .buttonStyle(.borderless).font(Signal.sans(12))
            }
            ForEach(Array(item.controls.enumerated()), id: \.offset) { _, c in
                Button(c.0) { ClockModel.run(c.1) }.controlSize(.small)
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .overlay(alignment: .top) { Hairline() }
    }
}

/// Programmer's drawer tab: the same list, with room to read it.
struct ClockDrawer: View {
    var body: some View {
        ClockPanel(embedded: true)
            .background(Signal.surface)
    }
}
