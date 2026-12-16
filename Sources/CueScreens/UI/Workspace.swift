import SwiftUI

/// The operator window, laid out like an editor:
///
///   toolbar:   mark · look · outputs ........ ◀ NEXT ▶ ........ clock · settings
///   left:      Ask / Playlists / Library
///   center:    Next and Program monitors, then the slide browser
///   bottom:    the service order, and the media bin
///   right:     the inspector: outputs, layers, timers, messages, props, macros, stage
struct MainView: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            Toolbar()
            Hairline()
            // What runs by itself, in reach everywhere but Engineer (which is only the I/O).
            if ui.mode != .engineer && !ui.customizingShow { ClockStrip() }
            CustomizeShowBanner()
            if ui.mode == .engineer {
                EngineerWorkspace()
            } else if ui.mode == .broadcast {
                BroadcastWorkspace()
            } else if ui.mode == .program && !ui.sidebar.showsSlides {
                // Programmer's Looks and Canvases pages, beside the same sidebar.
                HSplitView {
                    Sidebar().frame(minWidth: SidebarWidth.minimum, idealWidth: SidebarWidth.opening, maxWidth: 360)
                        .layoutPriority(0)
                    Group {
                        if ui.sidebar == .looks { LooksPage() } else { CanvasPage() }
                    }
                    .frame(minWidth: 640, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                }
            } else {
            // Both side columns drag out as far as the center's minimum allows,
            // half the window and more.
            HSplitView {
                Sidebar().frame(minWidth: SidebarWidth.minimum, idealWidth: SidebarWidth.opening, maxWidth: .infinity)
                    .layoutPriority(0)
                GeometryReader { geo in
                    let total = Double(geo.size.height)
                    let dock = !ui.browserVisible ? 0 : min(ui.dockHeight, max(UIState.dockMin, total - ui.monitorHeight - 140))
                    let monitors = !ui.monitorsVisible ? 0 : min(ui.monitorHeight, max(UIState.monitorMin, total - dock - 140))
                    VStack(spacing: 0) {
                        if ui.monitorsVisible {
                            Monitors().frame(height: CGFloat(monitors)).showGate(.monitors)
                            // The monitors' bottom edge drags too: down for bigger monitors, up for more slides.
                            ResizeHandle(value: $ui.monitorHeight, range: UIState.monitorMin...max(UIState.monitorMin, total - dock - 140),
                                         reset: UIState.monitorDefault, growsDown: true)
                        }
                        // The show's transitions, in reach. Edit mode only.
                        if ui.mode == .program { TransitionBar(); Hairline() }
                        GateChips(gates: [.fireSlides, .editSlides])
                        SlideArea().frame(maxWidth: .infinity, maxHeight: .infinity)
                        // The service order is its own strip under the slides, apart from the media and audio browser.
                        if ui.serviceVisible { Hairline(); ServiceStrip() }
                        if ui.browserVisible {   // Show mode hides the media and audio browser unless the church opens it
                            ResizeHandle(value: $ui.dockHeight, range: UIState.dockMin...max(UIState.dockMin, total - monitors - 140),
                                         reset: UIState.dockDefault, growsDown: false)
                            BottomDock().frame(height: CGFloat(dock)).showGate(.bottomDock)
                        }
                    }
                }
                .frame(minWidth: 420, maxWidth: .infinity)
                .layoutPriority(1)
                if ui.mode == .program && !ui.customizingShow {
                    ProgrammerInspector().frame(minWidth: 300, idealWidth: 340, maxWidth: .infinity)
                        .layoutPriority(0)
                } else {
                    Inspector().frame(minWidth: 260, idealWidth: 320, maxWidth: .infinity)
                        .layoutPriority(0)
                }
            }
            }
        }
        .background(Signal.bg)
        .foregroundStyle(Signal.ink)
        .font(Signal.body)
        .tint(Signal.accent)
        .onChange(of: store.show.screens) { OutputWindows.shared.sync() }
        .onAppear { SidebarWidth.openNarrow(); DesignWindow.shared.opener = openWindow }
        .sheet(isPresented: $ui.showLyricPaste) { LyricPasteSheet() }
        .sheet(isPresented: $ui.showImport) { ImportSheet() }
        .sheet(isPresented: $ui.showTiming) { if let id = ui.presentationID { TimingEditor(presentationID: id) } }
        .sheet(isPresented: $ui.showBible) { BibleSheet() }
        .sheet(item: $ui.newSlideAfter) { NewSlideSheet(request: $0) }
    }
}

// MARK: - Toolbar

struct Toolbar: View {
    var store = Store.shared
    var live = Live.shared
    var ui = UIState.shared
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    CueScreensLogo().frame(width: 18, height: 19)
                    Text("SCREENS").font(Signal.sans(13, .bold)).tracking(13 * 0.09)   // the logo says Churchfront
                }
                .padding(.leading, 76)          // clear of the window buttons
                Hairline(vertical: true).frame(height: 16)
                ModeSwitch()                    // always here, so it never moves
                if ui.mode == .operate { CustomizeShowButton() }
                lookMenu.showGate(.lookMenu, compact: true)
            }
            .fixedSize()
            Spacer(minLength: 16)
            transport
            Spacer(minLength: 16)
            HStack(spacing: 12) {
                paneButtons
                Hairline(vertical: true).frame(height: 16)
                monitorsButton.showGate(.monitors, compact: true)
                screensButton.showGate(.screensButton, compact: true)
                outputs.showGate(.outputsSwitch, compact: true)
                Text(StageItemView.clock("h:mm:ss").string(from: live.now)).font(Brand.mono(13, .semibold))
                    .foregroundStyle(Brand.dim).frame(width: 74, alignment: .trailing)
                SettingsLink { Image(systemName: "slider.horizontal.3").foregroundStyle(Brand.dim) }
                    .buttonStyle(.plain).help("Settings").padding(.trailing, 14)
            }
            .fixedSize()
        }
        .frame(height: 48)
        .background { ZStack { Signal.chrome; TitleBarArea() } }    // drag to move, double click to zoom
    }

    private var lookMenu: some View {
        Menu {
            ForEach(store.show.looks) { l in
                Button(l.name) { live.perform(.setLook(l.id)) }
            }
            Divider()
            Button("Edit looks, themes and stage…") { DesignWindow.open(.look(nil)) }
        } label: {
            HStack(spacing: 5) {
                Caps("Look")
                Text(store.currentLook.name).font(Signal.sans(13, .semibold))
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Brand.dim)
            }
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .help("Choose the look: what every screen shows right now")
    }

    /// Show or hide the service rail and the media and audio browser from the top bar.
    private var paneButtons: some View {
        HStack(spacing: 2) {
            paneButton("list.bullet.rectangle", on: ui.serviceVisible, help: ui.serviceOff ? "Show the service (Command Option 1)" : "Hide the service (Command Option 1)") { ui.serviceOff.toggle() }
            if ui.mode == .program {
                paneButton("square.grid.2x2", on: ui.browserVisible && ui.bottom == .macros, help: "Macros: drag one onto a slide") { ui.toggleBrowser(.macros) }
                paneButton("clock", on: ui.browserVisible && ui.bottom == .clock, help: "By the clock: everything that runs by itself") { ui.toggleBrowser(.clock) }
            }
            if ui.shows(.bottomDock) {
                paneButton("photo.on.rectangle", on: ui.browserVisible && ui.bottom == .media, help: "Media browser (Command Option 2)") { ui.toggleBrowser(.media) }
                paneButton("music.note.list", on: ui.browserVisible && ui.bottom == .audio, help: "Audio browser (Command Option 3)") { ui.toggleBrowser(.audio) }
            }
        }
    }

    private func paneButton(_ icon: String, on: Bool, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12))
                .foregroundStyle(on ? Signal.accent : Signal.inkSubtle)
                .frame(width: 28, height: 24)
                .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(on ? Signal.accentSoft : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
    }

    /// Shows or hides the Program and Next monitors above the slides.
    private var monitorsButton: some View {
        Button { ui.monitorsOff.toggle() } label: {
            Image(systemName: ui.monitorsOff ? "rectangle.split.2x1.slash" : "rectangle.split.2x1")
                .font(.system(size: 12))
                .foregroundStyle(ui.monitorsOff ? Signal.inkSubtle : Signal.inkMuted)
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(ui.monitorsOff ? "Show the Program and Next monitors (Command Option P)" : "Hide the Program and Next monitors (Command Option P)")
        .accessibilityLabel(ui.monitorsOff ? "Show monitors" : "Hide monitors")
    }

    private var screensButton: some View {
        Button { openWindow(id: "screens") } label: {
            HStack(spacing: 6) {
                Image(systemName: "display.2").font(.system(size: 12))
                // The word goes when four modes need the room; the icon and its help stay.
                if UIState.Mode.visible.count < 4 { LabelText("Screens", size: 11) }
                if !hasPresentationScreen || DisplayCheck.needsLook { Circle().fill(Signal.warning).frame(width: 6, height: 6) }
            }
            .foregroundStyle(Signal.inkMuted)
        }
        .buttonStyle(.plain)
        .help(!hasPresentationScreen ? "Choose your presentation screen"
              : !DisplayCheck.missing.isEmpty ? "Not connected: \(DisplayCheck.missing.map(\.name).joined(separator: ", ")). Click for Screen setup."
              : !DisplayCheck.swappable.isEmpty ? "Two identical displays: check they haven't swapped. Click for Screen setup."
              : "Screen setup")
    }

    private var hasPresentationScreen: Bool {
        store.show.screens.contains { $0.role == .audience && $0.enabled && $0.output != .none }
    }

    private var transport: some View {
        HStack(spacing: 4) {
            transportButton("backward.end.fill", "Previous slide") { live.perform(.previous) }
            PrimaryButton(title: "Next", icon: "play.fill", height: Signal.controlSM) { live.perform(.next) }
                // Says that announcement loops are stepped over, which surprised a tester.
                .help("Next slide (space). From the end of an item, the next song, message or reading: announcement loops are skipped, so fire them by clicking.")
                .accessibilityLabel("Next slide")
            transportButton("forward.end.fill", "Next playlist item") { live.perform(.nextItem) }
            Hairline(vertical: true).frame(height: 16).padding(.horizontal, 8)
            ClearBar()
        }
    }

    private func transportButton(_ icon: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 10)).foregroundStyle(Signal.inkMuted)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }

    private var outputs: some View {
        SignalSwitch(label: "Outputs", isOn: Binding(get: { live.showScreens }, set: { v in
            live.showScreens = v
            OutputWindows.shared.sync()
        }))
        .help("Show or hide every output (Command 1)")
    }
}

// MARK: - Monitors

struct Monitors: View {
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        GeometryReader { geo in
            // Two 16:9 monitors side by side, as large as the space allows.
            let w = max(120, min((geo.size.width - 32 - 14) / 2, (geo.size.height - 24 - 22) * 16 / 9))
            HStack(spacing: 14) {
                pair.frame(width: w * 2 + 14)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Signal.surface)
    }

    private var pair: some View {
        HStack(spacing: 14) {
            // Program on the left, Next on the right: volunteers read left to right, now then next.
            monitor(title: "Program", detail: programDetail, isProgram: true) {
                if let main = store.show.screens.first(where: { $0.role == .audience && $0.enabled }) {
                    ScreenComposite(screenID: main.id)
                } else {
                    Brand.well
                }
            }
            monitor(title: "Next", detail: nextDetail, isProgram: false) {
                if let ps = live.slide == nil ? firstFocused : live.nextSlide, let p = presentationForNext {
                    CanvasFit(transparent: true) { SlideCanvas(slide: ps.slide, theme: store.theme(for: p)) }
                } else {
                    Brand.well
                }
            }
        }
    }

    private var onAir: Bool { live.slide != nil || live.media != nil || live.announcement != nil }

    private var firstFocused: PlaySlide? {
        store.presentation(live.focusPresentationID)?.ordered().first { $0.slide.enabled }
    }
    private var presentationForNext: Presentation? {
        if live.slide == nil { return store.presentation(live.focusPresentationID) }
        // Next can be the first slide of the next playlist item.
        if let next = live.step(from: live.slide, by: 1, crossItems: true) { return store.presentation(next.presentationID) }
        return live.presentation(for: live.slide)
    }
    private var nextDetail: String {
        guard let ps = live.slide == nil ? firstFocused : live.nextSlide else { return "Nothing next" }
        return "\(ps.group.name) · \(ps.index + 1)"
    }
    private var programDetail: String {
        guard let p = live.presentation(for: live.slide), let s = live.currentSlide else {
            // An announcement on its own layer is on the screens too.
            if let a = live.presentation(for: live.announcement), let c = live.announcement {
                return "\(a.name) · \(c.index + 1)/\(a.ordered().count)"
            }
            return live.media != nil ? "Media" : "Clear"
        }
        return "\(p.name) · \(s.group.name) · \(s.index + 1)/\(p.ordered().count)"
    }

    private func monitor<V: View>(title: String, detail: String, isProgram: Bool, @ViewBuilder content: () -> V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Tally(state: isProgram ? (onAir ? .program : .off) : .preview, label: title)
                Text(detail).font(Signal.bodySm).foregroundStyle(Signal.inkMuted).lineLimit(1)
                Spacer()
            }
            content()
                .aspectRatio(16 / 9, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: Signal.rSM)
                    .stroke(isProgram ? (onAir ? Signal.program : Signal.line) : Signal.line, lineWidth: isProgram && onAir ? 1.5 : 1))
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Bottom dock

/// A drag handle along a section's edge: drag to resize, double-click
/// to put it back. `growsDown`: the section above the handle (dragging down makes
/// it bigger); otherwise the section below it.
struct ResizeHandle: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var reset: Double
    var growsDown: Bool
    @State private var start: Double?
    @State private var hovering = false

    var body: some View {
        ZStack {
            Rectangle().fill(hovering || start != nil ? Signal.accent.opacity(0.5) : Brand.line).frame(height: hovering || start != nil ? 2 : 1)
            Capsule().fill(hovering || start != nil ? Signal.accent : Brand.line).frame(width: 36, height: 4)
        }
        .frame(height: 9)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onHover { h in
            hovering = h
            if h { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
        }
        .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
            .onChanged { v in
                if start == nil { start = value }
                let moved = Double(v.translation.height) * (growsDown ? 1 : -1)
                value = min(range.upperBound, max(range.lowerBound, (start ?? value) + moved))
            }
            .onEnded { _ in start = nil })
        .onTapGesture(count: 2) { value = reset }
        .help("Drag to resize. Double-click to reset.")
    }
}

/// The bottom dock: the media and audio browser.
struct BottomDock: View {
    @Bindable var ui = UIState.shared
    var body: some View {
        VStack(spacing: 0) {
            // Programmer's drawer has tabs (Macros, By the clock, Media, Audio), drawn like the sidebar's.
            if ui.mode == .program {
                Segments(items: UIState.Bottom.visible.map { ($0, $0.rawValue) }, selection: $ui.bottom, spacing: 18)
                    .padding(.horizontal, 16)
                    .background(Signal.surfaceHeader)
            }
            MediaBrowser()
                .frame(maxHeight: .infinity, alignment: .top)
        }
        .background(Brand.panel)
    }
}

/// The service order as one slim rail of pills under the slides: section names as quiet
/// dividers, the live item red with its slide number and progress, the next one green. Click an
/// item to open it in the center; double-click to fire its first slide. Shown or hidden from the
/// toolbar's Service button.
struct ServiceStrip: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        let pl = store.playlist(ui.playlistID) ?? store.currentPlaylist
        HStack(spacing: 0) {
            Text(pl?.name ?? "No service").font(Signal.sans(11, .semibold)).foregroundStyle(Signal.inkMuted)
                .lineLimit(1).frame(maxWidth: 150, alignment: .leading).padding(.leading, 12)
                .help("The service shown here. Choose another under Service on the left.")
            Rectangle().fill(Signal.line).frame(width: 1, height: 18).padding(.horizontal, 10)
            if let pl {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(pl.items.enumerated()), id: \.element.id) { i, item in
                                pill(pl, i, item).id(item.id)
                            }
                        }
                        .padding(.trailing, 12).padding(.vertical, 6)
                    }
                    .onChange(of: live.slide?.itemIndex) { _, i in
                        if let i, pl.items.indices.contains(i) { withAnimation { proxy.scrollTo(pl.items[i].id, anchor: .center) } }
                    }
                }
            } else {
                Text("No service yet. Make one under Service on the left.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                Spacer()
            }
        }
        .frame(height: 40)
        .background(Brand.panel)
    }

    private func liveIndex(_ pl: Playlist) -> Int? { live.slide?.playlistID == pl.id ? live.slide?.itemIndex : nil }

    private func nextIndex(_ pl: Playlist) -> Int? {
        guard let l = liveIndex(pl) else { return nil }
        return pl.items.indices.first { j in
            guard j > l, case .presentation = pl.items[j].kind else { return false }
            return true
        }
    }

    @ViewBuilder private func pill(_ pl: Playlist, _ i: Int, _ item: PlaylistItem) -> some View {
        switch item.kind {
        case .header(let name):
            HStack(spacing: 6) {
                if i > 0 { Rectangle().fill(Signal.line).frame(width: 1, height: 18).padding(.trailing, 4) }
                if let c = item.color { Circle().fill(c.color).frame(width: 6, height: 6) }
                Text(name.uppercased()).font(Signal.sans(10, .bold)).tracking(0.8).foregroundStyle(Signal.inkSubtle).lineLimit(1)
            }
            .padding(.leading, i > 0 ? 4 : 0)
        case .presentation(let pid):
            if let p = store.presentation(pid) { presentationPill(pl, i, p) }
        case .placeholder(let name):
            Text(name).font(Signal.sans(12).italic()).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                .padding(.horizontal, 10).frame(height: 26)
                .overlay(RoundedRectangle(cornerRadius: Signal.rSM).strokeBorder(Signal.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .help("A placeholder. Fill it under Service by dropping a presentation on it.")
        case .media(let m):
            HStack(spacing: 6) {
                Image(systemName: m.kind == .audio ? "waveform" : "film").font(.system(size: 10)).foregroundStyle(Signal.inkSubtle)
                Text(m.name).font(Signal.sans(12)).lineLimit(1)
            }
            .foregroundStyle(Signal.inkMuted)
            .padding(.horizontal, 10).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised))
            .contentShape(Rectangle())
            .onTapGesture { live.perform(.playMedia(m)) }
            .help("Click to play")
        }
    }

    private func presentationPill(_ pl: Playlist, _ i: Int, _ p: Presentation) -> some View {
        let count = p.ordered().count
        let isLive = liveIndex(pl) == i
        let isNext = nextIndex(pl) == i
        let selected = ui.playlistID == pl.id && ui.itemIndex == i
        let n = isLive ? (live.slide?.index ?? 0) : 0
        return HStack(spacing: 6) {
            if isLive { Circle().fill(Signal.program).frame(width: 6, height: 6) }
            Text(p.name).font(Signal.sans(12, isLive || selected ? .semibold : .regular)).lineLimit(1)
            if isLive { Text("\(n + 1)/\(count)").font(Signal.mono(10)).foregroundStyle(Signal.inkMuted) }
            else if count > 1 { Text("\(count)").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle) }
        }
        .foregroundStyle(isLive || isNext || selected ? Signal.ink : Signal.inkMuted)
        .padding(.horizontal, 10).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(isLive ? Signal.program.opacity(0.18) : isNext ? Signal.preview.opacity(0.12) : Signal.surfaceRaised))
        .overlay(alignment: .bottomLeading) {
            if isLive, count > 0 {
                GeometryReader { g in
                    Rectangle().fill(Signal.program).frame(width: g.size.width * CGFloat(n + 1) / CGFloat(count), height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
                .clipShape(RoundedRectangle(cornerRadius: Signal.rSM))
            }
        }
        .overlay(RoundedRectangle(cornerRadius: Signal.rSM)
            .stroke(isLive ? Signal.program : isNext ? Signal.preview.opacity(0.6) : selected ? Signal.accent : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            open(pl, i, p)
            live.perform(.triggerPlaylistItem(playlist: pl.id, item: i, slide: 0))
        }
        .onTapGesture { open(pl, i, p) }
        .help(isLive ? "Live: slide \(n + 1) of \(count)" : isNext ? "Up next. Double-click to start it." : "Click to open. Double-click to start it.")
    }

    private func open(_ pl: Playlist, _ i: Int, _ p: Presentation) {
        ui.presentationID = p.id; ui.playlistID = pl.id; ui.itemIndex = i; ui.editing = false; ui.playlistScroll = pl.items[i].id
    }
}

/// The service order as clips on a track. Each clip is a presentation, as
/// wide as its slide count, striped with its groups' colors. The live slide
/// carries the playhead.
struct ServiceTimeline: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        if let pl = store.playlist(ui.playlistID) ?? store.currentPlaylist {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 4) {
                        ForEach(Array(pl.items.enumerated()), id: \.element.id) { i, item in
                            clip(pl, i, item).id(item.id)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 7)
                }
                .onChange(of: live.slide?.itemIndex) { _, i in
                    if let i, pl.items.indices.contains(i) { withAnimation { proxy.scrollTo(pl.items[i].id, anchor: .center) } }
                }
            }
        } else {
            Text("No playlist yet. Ask for this Sunday's service, or make one under Service.")
                .font(Brand.font(12)).foregroundStyle(Brand.dim).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private func clip(_ pl: Playlist, _ i: Int, _ item: PlaylistItem) -> some View {
        switch item.kind {
        case .header(let name):
            VStack(alignment: .leading, spacing: 4) {
                Caps(name, color: item.color?.color ?? Brand.dim)
                Rectangle().fill(item.color?.color ?? Brand.faint).frame(width: item.color == nil ? 1 : 2, height: 34)
            }
            .frame(minWidth: 70, alignment: .leading)
            .padding(.leading, i == 0 ? 0 : 10)
        case .presentation(let pid):
            if let p = store.presentation(pid) {
                presentationClip(pl, i, p)
            }
        case .placeholder(let name):
            VStack(alignment: .leading, spacing: 4) {
                Text(name).font(Signal.sans(11).italic()).foregroundStyle(Signal.inkMuted).lineLimit(1)
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(Signal.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])).frame(height: 22)
            }
            .frame(width: 110)
            .help("A placeholder. Fill it under Service by dropping a presentation on it.")
        case .media(let m):
            VStack(alignment: .leading, spacing: 4) {
                Text(m.name).font(Brand.font(11, .semibold)).lineLimit(1)
                RoundedRectangle(cornerRadius: 3).fill(Brand.raised).frame(height: 22)
                    .overlay(Image(systemName: m.kind == .audio ? "waveform" : "film").font(.system(size: 10)).foregroundStyle(Brand.dim))
            }
            .frame(width: 110)
            .onTapGesture { live.perform(.playMedia(m)) }
            .help("Click to play")
        }
    }

    private func presentationClip(_ pl: Playlist, _ i: Int, _ p: Presentation) -> some View {
        let slides = p.ordered()
        let isLiveItem = live.slide?.playlistID == pl.id && live.slide?.itemIndex == i
        let selected = ui.playlistID == pl.id && ui.itemIndex == i
        let unit: CGFloat = 13
        let width = max(96, CGFloat(slides.count) * unit)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                if isLiveItem { Circle().fill(Signal.program).frame(width: 6, height: 6) }
                Text(p.name).font(Brand.font(11.5, .semibold)).lineLimit(1)
                    .foregroundStyle(selected || isLiveItem ? Brand.grey : Brand.dim)
                Spacer(minLength: 0)
                Text("\(slides.count)").font(Brand.mono(10)).foregroundStyle(Brand.faint)
            }
            ZStack(alignment: .leading) {
                HStack(spacing: 1) {
                    ForEach(slides) { ps in
                        Rectangle().fill(ps.group.color.color.opacity(ps.slide.enabled ? 0.9 : 0.3))
                            .contentShape(Rectangle())
                            .onTapGesture {
                                // Firing from the service also opens it in the center.
                                ui.presentationID = p.id; ui.playlistID = pl.id; ui.itemIndex = i; ui.editing = false; ui.playlistScroll = pl.items[i].id
                                live.perform(.triggerPlaylistItem(playlist: pl.id, item: i, slide: ps.index))
                            }
                            .help("\(ps.group.name) · \(ps.index + 1)")
                    }
                }
                .frame(height: 22)
                .clipShape(RoundedRectangle(cornerRadius: 3))
                if isLiveItem, let idx = live.slide?.index, slides.count > 0 {
                    let x = (width / CGFloat(slides.count)) * (CGFloat(idx) + 0.5)
                    Rectangle().fill(Signal.program).frame(width: 2, height: 32).offset(x: x - 1)
                }
            }
            .frame(width: width)
        }
        .frame(width: width)
        .padding(6)
        .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(selected ? Signal.accentSoft : Signal.surfaceRaised))
        .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(isLiveItem ? Signal.program : .clear))
        .onTapGesture {
            ui.presentationID = p.id; ui.playlistID = pl.id; ui.itemIndex = i; ui.editing = false; ui.playlistScroll = pl.items[i].id
        }
        .help("Click to open it. Click a colored slide to put that slide live.")
    }
}

/// The clear commands, along the top. Each one lights
/// while its layer has something on it. Labels give way to icons when the
/// window is narrow; the help text names each one either way.
struct ClearBar: View {
    var live = Live.shared
    @State private var noLogo = false

    struct Item: Identifiable {
        var id: String { title }
        var title: String, icon: String, key: String?, action: Action, on: Bool
    }

    private var items: [Item] {
        [
            Item(title: "Slide", icon: "text.alignleft", key: "F2", action: .clear(.slide), on: live.currentSlide != nil),
            Item(title: "Media", icon: "film", key: "F3", action: .clear(.media), on: live.media != nil),
            Item(title: "Audio", icon: "speaker.wave.2", key: nil, action: .stopAudio, on: live.audio != nil),
            Item(title: "Overlays", icon: "square.on.square", key: "F4", action: .clear(.props), on: !live.props.isEmpty),
            Item(title: "Messages", icon: "text.bubble", key: "F5", action: .clear(.messages), on: live.message != nil),
            Item(title: "Announcements", icon: "megaphone", key: nil, action: .clear(.announcements), on: live.announcement != nil),
            Item(title: "To logo", icon: "seal", key: "F6", action: .clearToLogo, on: live.logo),
        ]
    }

    private var anythingLive: Bool {
        live.currentSlide != nil || live.media != nil || live.audio != nil || !live.props.isEmpty || live.message != nil || live.announcement != nil
    }

    var body: some View {
        HStack(spacing: 6) {
            // Clear all glows red while anything is up.
            Button { live.perform(.clearAll) } label: {
                Text("Clear all").font(Signal.sans(11, .bold)).textCase(.uppercase).tracking(0.6)
                    .lineLimit(1).fixedSize()
                    .foregroundStyle(anythingLive ? Signal.ink : Signal.inkMuted)
                    .padding(.horizontal, 12).frame(height: 28)
                    .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(anythingLive ? Signal.program.opacity(0.2) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(anythingLive ? Signal.program : Signal.lineStrong, lineWidth: anythingLive ? 1.5 : 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Clear every layer (F1). Drag onto a slide to clear everything there.")
                .slideCommand(SlideCommand(title: "Clear all", actions: [.clearAll]))
            ViewThatFits(in: .horizontal) {
                row(labels: true)
                row(labels: false)
            }
            .showGate(.layerClears, compact: true)
        }
    }

    private func glows(_ item: Item) -> Bool { item.action != .clearToLogo }

    private func row(labels: Bool) -> some View {
        HStack(spacing: 2) {
            ForEach(items) { item in
                Button {
                    live.perform(item.action)
                    // To logo with no logo set only clears: say so, and where to set one.
                    if item.action == .clearToLogo, Store.shared.show.logo == nil { noLogo = true }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: item.icon).font(.system(size: 10))
                        if labels { Text(item.title).font(Signal.sans(11, .semibold)).lineLimit(1).fixedSize() }
                    }
                    // A layer that's showing glows red; click it to clear it. To logo isn't a layer, so it keeps the accent underline.
                    .foregroundStyle(item.on ? Signal.ink : Signal.inkSubtle)
                    .padding(.horizontal, labels ? 8 : 7).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(item.on ? (glows(item) ? Signal.program.opacity(0.2) : Signal.surfaceRaised) : .clear))
                    .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(item.on && glows(item) ? Signal.program : .clear, lineWidth: 1))
                    .overlay(alignment: .bottom) {
                        if item.on && !glows(item) { Rectangle().fill(Signal.accent).frame(height: 2).padding(.horizontal, 6) }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.title == "To logo" ? "Clear to logo" : "Clear \(item.title.lowercased())")
                .popover(isPresented: Binding(get: { noLogo && item.action == .clearToLogo }, set: { if !$0 { noLogo = false } }),
                         arrowEdge: .bottom) {
                    Text("No logo is set, so the screens were cleared to black. Choose a logo in Settings, General.")
                        .font(Signal.sans(12)).frame(width: 260).padding(12)
                }
                .help("Clear \(item.title == "To logo" ? "to the logo" : item.title.lowercased())" + (item.key.map { " (\($0))" } ?? "")
                      + ". Drag onto a slide to clear it there.")
                // Drag a clear onto a slide, as the Layers rows allowed in older versions.
                .slideCommand(SlideCommand(title: item.title == "To logo" ? "Clear to logo" : "Clear \(item.title.lowercased())", actions: [item.action]))
            }
        }
        .fixedSize()
    }
}

/// Show mode or Edit mode, as in CueStack, always in the toolbar; click to
/// switch (Command-M). Show mode hides what CueStack runs.
struct ShowModeButton: View {
    var ui = UIState.shared
    @State private var hovering = false
    var body: some View {
        Button { Live.shared.perform(.showMode(!ui.showMode), source: "operator") } label: {
            HStack(spacing: 6) {
                Image(systemName: ui.showMode ? "play.rectangle.fill" : "slider.horizontal.below.rectangle").font(.system(size: 11))
                LabelText(ui.showMode ? "Show mode" : "Edit mode", size: 11)
            }
            .foregroundStyle(ui.showMode ? Signal.accent : Signal.inkMuted)
            .frame(width: 128, height: 24)          // the same size in both modes
            .background(Capsule().fill(ui.showMode ? Signal.accentSoft : (hovering ? Signal.surfaceRaised : .clear)))
            .overlay(Capsule().stroke(ui.showMode ? .clear : Signal.line))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(ui.showMode
              ? "Show mode: slides, messages, stage messages and clears; Churchfront Cues runs the rest. Click for Edit mode (Command-M)."
              : "Edit mode: everything. Click for Show mode, for services run from Churchfront Cues (Command-M).")
    }
}

/// Opens the Show mode customizer.
struct CustomizeShowButton: View {
    var ui = UIState.shared
    var body: some View {
        Button {
            if ui.customizingShow { ui.finishCustomizing() } else { ui.customizeShowMode() }
        } label: {
            Image(systemName: "slider.horizontal.below.square.and.square")
                .font(.system(size: 12))
                .foregroundStyle(ui.customizingShow ? Signal.warning : Signal.inkMuted)
                .frame(width: 26, height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Customize Show mode: choose what stays open, locked or hidden while presenting")
    }
}

/// The left sidebar opens at 300 points every launch; it can be
/// dragged between 280 and 460. SwiftUI's split view gives no handle on its dividers, so
/// this moves the first divider of the operator window's split view directly.
@MainActor
/// The side columns open where the operator left them (by default:
/// the service 300 wide, the inspector 508). HSplitView keeps no divider positions, so the split view
/// is found after the first layout, set, and watched for drags.
enum SidebarWidth {
    static let minimum: CGFloat = 280
    static let opening: CGFloat = 300
    static let inspectorDefault: CGFloat = 508
    private static var observer: Any?

    static var sidebar: CGFloat { CGFloat(UserDefaults.standard.object(forKey: "sidebarWidth") as? Double ?? Double(opening)) }
    static var inspector: CGFloat { CGFloat(UserDefaults.standard.object(forKey: "inspectorWidth") as? Double ?? Double(inspectorDefault)) }

    static func openNarrow() {
        // After the first layout and the first-launch window fit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard let w = NSApp.windows.first(where: { $0.title == "Shalom Screens" }),
                  let content = w.contentView, let split = splitView(in: content) else { return }
            let total = split.bounds.width, d = split.dividerThickness
            let left = max(minimum, sidebar)
            let right = min(max(260, inspector), total - left - 420 - 2 * d)
            split.setPosition(left, ofDividerAt: 0)
            split.setPosition(total - right - d, ofDividerAt: 1)
            if observer == nil {
                observer = NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split, queue: .main) { n in
                    guard let s = n.object as? NSSplitView, s.arrangedSubviews.count >= 3,
                          n.userInfo?["NSSplitViewDividerIndex"] != nil else { return }   // a drag, not a window resize
                    UserDefaults.standard.set(Double(s.arrangedSubviews[0].frame.width), forKey: "sidebarWidth")
                    UserDefaults.standard.set(Double(s.arrangedSubviews[2].frame.width), forKey: "inspectorWidth")
                }
            }
        }
    }

    private static func splitView(in v: NSView) -> NSSplitView? {
        if let s = v as? NSSplitView, s.arrangedSubviews.count >= 3 { return s }
        for sub in v.subviews { if let s = splitView(in: sub) { return s } }
        return nil
    }
}
