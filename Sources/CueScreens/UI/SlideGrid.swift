import SwiftUI

struct SlideArea: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared

    var body: some View {
        VStack(spacing: 0) {
            content
            if !ui.editing, ui.presentationID != nil || ui.playlistID != nil { SlideSizeBar() }
        }
    }

    @ViewBuilder private var content: some View {
        if ui.editing, let id = ui.presentationID, store.presentation(id) != nil {
            EditorView(presentationID: id).id(id)
        } else if let plid = ui.playlistID, let pl = store.playlist(plid), inPlaylist(pl) {
            // From a playlist: every item's slides in one scroll.
            PlaylistSlides(playlistID: plid).id(plid)
        } else if let id = ui.presentationID, store.presentation(id) != nil {
            // A fresh grid per presentation: a lazy grid otherwise keeps the
            // last song's cells wherever the slide numbers match.
            SlideGrid(presentationID: id).id(id)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "rectangle.stack").font(.system(size: 40)).foregroundStyle(Brand.dim)
                Text("Choose a presentation from the library or a playlist").font(Brand.font(14)).foregroundStyle(Brand.dim)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// The foot of the slides: one slide size for every presentation, kept between launches.
struct SlideSizeBar: View {
    @Bindable var ui = UIState.shared
    var body: some View {
        HStack(spacing: 8) {
            ScreenTransitionsBar()
            Spacer()
            Button { ui.thumbSize = max(140, ui.thumbSize - 40) } label: { Image(systemName: "square.grid.3x3").font(.system(size: 10)) }
                .buttonStyle(.plain).foregroundStyle(Signal.inkSubtle).help("Smaller slides")
            Slider(value: $ui.thumbSize, in: 140...420).frame(width: 140).controlSize(.mini).help("Slide size")
            Button { ui.thumbSize = min(420, ui.thumbSize + 40) } label: { Image(systemName: "square.grid.2x2").font(.system(size: 12)) }
                .buttonStyle(.plain).foregroundStyle(Signal.inkSubtle).help("Bigger slides")
        }
        .padding(.horizontal, 14).frame(height: 28)
        .background(Signal.surface)
        .overlay(alignment: .top) { Hairline() }
    }
}

/// Words and media fades for the whole show or one screen, at the foot of the slides.
/// A screen's own fade wins over the show's, the presentation's and the slide's.
struct ScreenTransitionsBar: View {
    @State private var store = Store.shared
    @AppStorage("transitionBarScreen") private var screenKey = ""      // "" is the show's (every screen)
    @State private var table = false
    @State private var editing: Layer? = nil

    private var screens: [ScreenConfig] { store.show.screens.filter { $0.enabled && $0.role != .stage } }
    private var screen: ScreenConfig? { screens.first { $0.id.uuidString == screenKey } }

    var body: some View {
        HStack(spacing: 8) {
            Button { table.toggle() } label: {
                Label("Transitions", systemImage: "rectangle.righthalf.inset.filled.arrow.right").font(Signal.sans(11))
            }
            .buttonStyle(.plain).foregroundStyle(table ? Signal.accent : Signal.inkMuted)
            .help("Words and media fades for every screen")
            .popover(isPresented: $table, arrowEdge: .top) { ScreenTransitionsTable().padding(14) }

            Menu {
                Button("All screens") { screenKey = "" }
                Divider()
                ForEach(screens) { s in Button(s.name) { screenKey = s.id.uuidString } }
            } label: { Text(screen?.name ?? "All screens").font(Signal.sans(11)) }
            .menuStyle(.borderlessButton).fixedSize()
            .help("Which screen the Words and Media fades change")

            chip("Words", .slide)
            chip("Media", .media)
        }
    }

    private func current(_ layer: Layer) -> Transition? {
        layer == .media ? screen?.mediaTransition : screen?.slideTransition
    }

    private func show(_ layer: Layer) -> Transition { layer == .media ? store.show.mediaTransition : store.show.slideTransition }

    private func chip(_ title: String, _ layer: Layer) -> some View {
        let own = current(layer)
        return HStack(spacing: 5) {
            Text(title).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            Button { editing = layer } label: {
                Text((own ?? show(layer)).summary).font(Signal.mono(11))
                    .foregroundStyle(own != nil ? Signal.accent : Signal.ink)
                    .padding(.horizontal, 7).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(own != nil ? Signal.accentSoft : Signal.surfaceRaised))
            }
            .buttonStyle(.plain)
            .help(own != nil ? "\(screen?.name ?? "") has its own \(title.lowercased()) fade" : "The show's \(title.lowercased()) fade")
            .popover(isPresented: Binding(get: { editing == layer }, set: { if !$0 { editing = nil } }), arrowEdge: .top) {
                Group {
                    if let s = screen {
                        InheritedTransitionEditor(title: "\(s.name): \(title.lowercased())", transition: ScreenTransitions.binding(s.id, layer),
                                                  inherited: show(layer), inheritedFrom: "the show's, or the song's and slide's", opaque: layer == .media)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Every screen: \(title.lowercased())").font(Signal.sans(12, .semibold))
                            TransitionEditor(transition: ScreenTransitions.showBinding(layer), opaque: layer == .media)
                            Text("Songs and slides can set their own. A screen's own fade wins over all of them.")
                                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                        }
                    }
                }
                .padding(14).frame(width: 340)
            }
        }
    }
}

/// Every audience screen with its own words and media fades, or the show's.
struct ScreenTransitionsTable: View {
    @State private var store = Store.shared
    private var screens: [ScreenConfig] { store.show.screens.filter { $0.enabled && $0.role != .stage } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Transitions by screen").font(Signal.sans(13, .semibold))
                Spacer()
                Text("Show: words \(store.show.slideTransition.summary), media \(store.show.mediaTransition.summary)")
                    .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 8) {
                GridRow {
                    Text("Screen"); Text("Words (lyrics, text)"); Text("Media (backgrounds, video)")
                }
                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                ForEach(screens) { s in
                    Divider().gridCellUnsizedAxes(.horizontal)
                    GridRow {
                        Text(s.name).font(Signal.sans(12))
                        CompactScreenTransition(screenID: s.id, layer: .slide).frame(width: 300, alignment: .leading)
                        CompactScreenTransition(screenID: s.id, layer: .media).frame(width: 300, alignment: .leading)
                    }
                }
            }
            Text("A screen's own fade wins over the show's, the song's and the slide's. Stage screens always cut.")
                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        }
        .frame(width: 800)
    }
}

/// One screen's fade for one layer, small enough for a table row: Show's, or its own kind and length.
struct CompactScreenTransition: View {
    var screenID: UUID
    var layer: Layer
    @State private var store = Store.shared

    var body: some View {
        let b = ScreenTransitions.binding(screenID, layer)
        let inherited = layer == .media ? store.show.mediaTransition : store.show.slideTransition
        HStack(spacing: 6) {
            Toggle("Own", isOn: Binding(get: { b.wrappedValue != nil }, set: { b.wrappedValue = $0 ? inherited : nil }))
                .toggleStyle(.checkbox).font(Signal.sans(11))
                .help("Give this screen its own fade instead of the show's")
            if let t = b.wrappedValue {
                Picker("", selection: Binding(get: { t.kind }, set: { var n = t; n.kind = $0; b.wrappedValue = n })) {
                    ForEach(Transition.Kind.allCases) { Text($0.title).tag($0) }
                }
                .labelsHidden().fixedSize().controlSize(.small)
                .help("How the change looks: Cut is instant, the others blend or move")
                if t.kind != .cut {
                    Slider(value: Binding(get: { t.duration }, set: { var n = t; n.duration = ($0 * 10).rounded() / 10; b.wrappedValue = n }), in: 0.1...3)
                        .frame(width: 70).controlSize(.mini)
                        .help("How long the fade takes, in seconds")
                    Text(String(format: "%.1f s", t.duration)).font(Signal.mono(11)).foregroundStyle(Signal.accent)
                }
            } else {
                Text("Show's (\(inherited.summary))").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            }
        }
    }
}

enum ScreenTransitions {
    /// A screen's own fade for the words (`.slide`) or the media layer; nil follows the show.
    static func binding(_ id: UUID, _ layer: Layer) -> Binding<Transition?> {
        Binding(
            get: {
                let s = Store.shared.show.screens.first { $0.id == id }
                return layer == .media ? s?.mediaTransition : s?.slideTransition
            },
            set: { t in
                Store.shared.editShow { show in
                    guard let i = show.screens.firstIndex(where: { $0.id == id }) else { return }
                    if layer == .media { show.screens[i].mediaTransition = t } else { show.screens[i].slideTransition = t }
                }
            })
    }

    static func showBinding(_ layer: Layer) -> Binding<Transition> {
        Binding(
            get: { layer == .media ? Store.shared.show.mediaTransition : Store.shared.show.slideTransition },
            set: { t in Store.shared.editShow { if layer == .media { $0.mediaTransition = t } else { $0.slideTransition = t } } })
    }
}

extension SlideArea {
    /// The playlist view only when what's open is in it (or nothing is): a
    /// presentation opened from elsewhere, say by the assistant, shows on its own.
    func inPlaylist(_ pl: Playlist) -> Bool {
        guard let id = ui.presentationID else { return true }
        return pl.items.contains { if case .presentation(let p) = $0.kind { return p == id } else { return false } }
    }
}

struct SlideGrid: View {
    var presentationID: UUID
    /// Set when this grid is one item's section of a playlist's slides:
    /// it scrolls with the others instead of on its own, and fires as that item.
    var playlistID: UUID? = nil
    var item: Int? = nil
    @State private var arranging = false
    @State private var timing = false
    @Bindable var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared

    @State private var confirmDelete: PlaySlide?
    @State private var renamingTitle: UUID?

    var body: some View {
        // The assistant can replace or delete the presentation on screen while
        // it works; show nothing for that moment rather than crash.
        if let p = store.presentation(presentationID) {
            if item != nil { section(p) } else { grid(p) }
        } else {
            Text("This presentation was removed.").font(Signal.bodySm).foregroundStyle(Signal.inkSubtle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func grid(_ p: Presentation) -> some View {
        let slides = p.ordered()
        let times = Dictionary(p.timedOrder().map { ($0.index, $0.time) }, uniquingKeysWith: { a, _ in a })
        return VStack(spacing: 0) {
            header(p)
            if let note = p.reviewNote {
                // Slides made from audio: a plain banner until someone has read the words through.
                HStack(spacing: 10) {
                    Text(note).font(Signal.bodySm).foregroundStyle(Signal.warning)
                    Spacer()
                    Button("Words checked") {
                        if var q = store.presentation(p.id) { q.reviewNote = nil; store.update(q) }
                    }.controlSize(.small)
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Signal.warning.opacity(0.08))
            }
            Divider().overlay(Brand.line)
            ScrollViewReader { proxy in
                ScrollView {
                    cells(p, slides, times)
                    .padding(14)
                }
                .confirmationDialog("Delete this slide?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                                    presenting: confirmDelete) { ps in
                    Button("Delete slide", role: .destructive) { SlideClipboard.delete(ps.slide.id, in: p.id) }
                } message: { ps in
                    Text("It comes out of \(ps.group.name) everywhere that group is used. There is no undo.")
                }
                .onChange(of: live.slide) { _, cue in
                    // The live cell keeps itself in view; this only covers a cell not drawn yet.
                    // Only the slide still live, and by the cell's own id (playlist cells carry
                    // their item), or fast Next presses threw the view back to the top of the song.
                    if let cue, cue.presentationID == presentationID, slides.indices.contains(cue.index) {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                            if Live.shared.slide == cue, LiveFollow.handled != cue { withAnimation(.easeOut(duration: 0.18)) { proxy.scrollTo(cellID(slides[cue.index]), anchor: .center) } }
                        }
                    }
                }
            }
        }
    }

    /// The slides as cells, for the grid on its own or a playlist section.
    private func cells(_ p: Presentation, _ slides: [PlaySlide], _ times: [Int: Double]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: ui.thumbSize), spacing: 14)], spacing: 16) {
            ForEach(slides) { ps in
                SlideThumb(ps: ps, theme: store.theme(for: p),
                           isLive: isLive(p, ps), isAnnouncement: p.kind == .announcement,
                           isNext: false /* only the live slide is highlighted */, cueTime: times[ps.index], presentationID: p.id,
                           isSelected: ui.selectedSlideID == ps.slide.id, takesCommands: false)
                    .id(cellID(ps))
                    .followsLive(p.kind != .announcement && isLive(p, ps) ? live.slide : nil)
                    // Drag onto another slide to move it there; a song moves its whole section.
                    .modifier(SlideReorder(spot: .init(presentationID: p.id, item: item, index: ps.index, groupIndex: ps.groupIndex), slideID: ps.slide.id,
                                           arrangement: shownArrangement(p), sections: p.movesWholeSections,
                                           firstInSection: ps.slideIndex == 0, lastInSection: ps.slideIndex == ps.group.slides.count - 1,
                                           enabled: ui.gate(.editSlides) == .open,
                                           // No picking slides up in Show mode, where a click
                                           // that wiggled a few points started a drag and didn't fire.
                                           draggable: !ui.showMode))
                    .modifier(SlideClick(firesOnPress: ui.showMode) { select(p, ps); if ui.allows(.fireSlides) { trigger(p, ps.index) } })
                    .contextMenu {
                        Button("Copy") { _ = SlideClipboard.copy([ps.slide.id], from: p.id) }
                        // Every change below is "Edit slides" in Show mode.
                        Button("Paste after") {
                            guard ui.allows(.editSlides) else { return }
                            if let last = SlideClipboard.paste(into: p.id, after: ps.slide.id).last { ui.selectedSlideID = last }
                        }
                        .disabled(!SlideClipboard.canPaste)
                        Button("Duplicate") { if ui.allows(.editSlides) { ui.selectedSlideID = SlideClipboard.duplicate(ps.slide.id, in: p.id) } }
                        Button("New slide after…") { if ui.allows(.editSlides) { ui.newSlideAfter = NewSlideRequest(presentationID: p.id, after: ps.slide.id) } }
                        Divider()
                        Button(ps.slide.enabled ? "Disable slide" : "Enable slide") { if ui.allows(.editSlides) { toggleEnabled(p, ps) } }
                        Button("Edit") { edit(p) }
                        Button("Delete slide", role: .destructive) { if ui.allows(.editSlides) { confirmDelete = ps } }
                        if let m = ps.slide.media {
                            Divider()
                            Button("Remove \(m.name)") { if ui.allows(.editSlides) { store.editSlide(ps.slide.id, in: p.id) { $0.media = nil } } }
                        }
                        if let a = ps.slide.audio {
                            Button("Remove \(a.name)") { if ui.allows(.editSlides) { store.editSlide(ps.slide.id, in: p.id) { $0.audio = nil } } }
                        }
                        if !ps.slide.actions.isEmpty {
                            Button("Remove all actions") { if ui.allows(.editSlides) { store.editSlide(ps.slide.id, in: p.id) { $0.actions = [] } } }
                        }
                    }
            }
            // No New slide tile in the grid; Edit mode has a + beside Edit in the header instead.
        }
    }

    /// Unique across a playlist, where a song can appear twice.
    private func cellID(_ ps: PlaySlide) -> String { item.map { "\($0)-\(ps.id)" } ?? ps.id }

    /// A click makes this the presentation (and playlist spot) Copy, Paste and Edit work on.
    private func select(_ p: Presentation, _ ps: PlaySlide) {
        ui.selectedSlideID = ps.slide.id
        if item != nil {
            ui.presentationID = p.id
            ui.itemIndex = item
        }
    }

    private func edit(_ p: Presentation) {
        guard ui.allows(.editSlides) else { return }
        ui.presentationID = p.id
        if let item { ui.itemIndex = item }
        ui.editing = true
    }

    /// The order this playlist item plays in: its own arrangement when it has one.
    private func ordered(_ p: Presentation) -> [PlaySlide] { p.playOrder(shownArrangement(p)) }

    /// The arrangement the cells are drawn in: the playlist item's own, else the presentation's.
    private func shownArrangement(_ p: Presentation) -> UUID? {
        if let pl = playlistID, let item, let a = store.playlist(pl)?.items[safe: item]?.arrangementID,
           p.arrangements.contains(where: { $0.id == a }) { return a }
        return p.arrangementID
    }

    /// One item of a playlist: its header and its slides, no scroll of its own.
    private func section(_ p: Presentation) -> some View {
        let slides = ordered(p)
        let times = Dictionary(p.timedOrder().map { ($0.index, $0.time) }, uniquingKeysWith: { a, _ in a })
        return VStack(alignment: .leading, spacing: 0) {
            header(p)
                .background(Signal.surface)
                .overlay(alignment: .bottom) { Hairline() }
            cells(p, slides, times).padding(14)
        }
        .confirmationDialog("Delete this slide?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            presenting: confirmDelete) { ps in
            Button("Delete slide", role: .destructive) { SlideClipboard.delete(ps.slide.id, in: p.id) }
        } message: { ps in
            Text("It comes out of \(ps.group.name) everywhere that group is used. There is no undo.")
        }
    }

    private func isNext(_ p: Presentation, _ ps: PlaySlide) -> Bool {
        guard let n = live.step(from: live.slide, by: 1, crossItems: item != nil) else { return false }
        return n.presentationID == p.id && n.index == ps.index && sameItem(n)
    }

    private func isLive(_ p: Presentation, _ ps: PlaySlide) -> Bool {
        let cue = p.kind == .announcement ? live.announcement : live.slide
        guard let cue else { return false }
        return cue.presentationID == p.id && cue.index == ps.index && sameItem(cue)
    }

    /// In a playlist, only the spot that fired lights up when a song is in it twice.
    private func sameItem(_ cue: Live.Cue) -> Bool {
        guard let item, cue.playlistID == playlistID, let i = cue.itemIndex else { return true }
        return i == item
    }

    private func trigger(_ p: Presentation, _ index: Int) {
        if let pl = playlistID, let item {
            live.perform(.triggerPlaylistItem(playlist: pl, item: item, slide: index))
        } else if let pl = ui.playlistID, let item = live.itemIndex(of: p.id, in: pl, near: ui.itemIndex) {
            live.perform(.triggerPlaylistItem(playlist: pl, item: item, slide: index))
        } else {
            live.perform(.triggerSlide(presentation: p.id, index: index))
        }
    }

    private func toggleEnabled(_ p: Presentation, _ ps: PlaySlide) {
        var p = p
        if let gi = p.groups.firstIndex(where: { $0.id == ps.group.id }),
           let si = p.groups[gi].slides.firstIndex(where: { $0.id == ps.slide.id }) {
            p.groups[gi].slides[si].enabled.toggle()
            store.update(p)
        }
    }

    @State private var chordNote: String?

    private func chordsMenu(_ p: Presentation) -> some View {
        let has = p.groups.contains { $0.slides.contains { $0.chords != nil } }
        return Menu {
            Button(has ? "Replace chord chart..." : "Add chord chart...") { addChart(p) }
            if has {
                Button("Remove chords") {
                    var c = p
                    for g in c.groups.indices { for s in c.groups[g].slides.indices { c.groups[g].slides[s].chords = nil } }
                    c.key = nil
                    store.update(c)
                    chordNote = "Removed the chords from \(p.name)."
                }
            }
            Divider()
            Menu("Key" + ((p.playKey ?? p.chartKey).map { ": \($0)" } ?? "")) {
                Button("Chart's key" + (p.chartKey.map { " (\($0))" } ?? "")) { setKey(p, nil) }
                Divider()
                ForEach(Transpose.keys, id: \.self) { k in
                    Button((p.playKey ?? p.chartKey) == k ? "✓ \(k)" : k) { setKey(p, k) }
                }
            }
            Button(stageNumbers ? "✓ Nashville numbers on stage" : "Nashville numbers on stage") {
                let on = !stageNumbers
                store.editShow { s in
                    for li in s.stageLayouts.indices { for ii in s.stageLayouts[li].items.indices { s.stageLayouts[li].items[ii].numbers = on } }
                }
            }
            if let n = chordNote { Divider(); Text(n) }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "music.note").font(.system(size: 10))
                LabelText(has ? "Chords" + ((p.playKey ?? p.chartKey).map { " \($0)" } ?? "") : "Chords", size: 11)
            }
            .foregroundStyle(has ? Signal.accent : Signal.inkMuted)
        }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
        .help("Chord charts show on the stage display")
    }

    private var stageNumbers: Bool {
        store.show.stageLayouts.flatMap(\.items).contains { $0.numbers }
    }

    private func setKey(_ p: Presentation, _ k: String?) {
        var c = p
        c.playKey = k
        store.update(c)
        chordNote = k.map { "\(p.name) plays in \($0)." } ?? "\(p.name) plays in its chart's key."
    }

    private func addChart(_ p: Presentation) {
        let panel = NSOpenPanel()
        panel.message = "Choose a chord chart: a ChordPro .txt or .cho, or a ProPresenter song that has chords"
        panel.allowedContentTypes = [.plainText, .text, .data]
        panel.allowsOtherFileTypes = true
        if let d = ChordCharts.defaultFolder { panel.directoryURL = d }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        UserDefaults.standard.set(url.deletingLastPathComponent().path, forKey: "chordChartsFolder")
        do { chordNote = try ChordCharts.attach(url, to: p).message }
        catch { chordNote = error.localizedDescription }
        Live.shared.log(chordNote ?? "")
    }

    /// The name, with the presentation's settings folded away behind a button. Open, they sit
    /// in a row underneath (wrapping when narrow).
    private func header(_ p: Presentation) -> some View {
        let open = ui.openSettings.contains(p.id)
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                title(p)
                if !open, let sum = summary(p) {
                    Text(sum).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                        .padding(.top, 13)
                }
                Spacer(minLength: 8)
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        if open { ui.openSettings.remove(p.id) } else { ui.openSettings.insert(p.id) }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 10))
                        Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(open ? Signal.accent : Signal.inkMuted)
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(open ? Signal.accent.opacity(0.12) : Signal.surfaceRaised.opacity(0.6)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(open ? "Hide the settings" : "Show the settings: arrangement, theme, chords, intro, timing")
                if !ui.showMode, ui.gate(.editSlides) == .open {
                    // A new slide at the end (the grid's big New slide tile took a whole cell).
                    Button { ui.newSlideAfter = NewSlideRequest(presentationID: p.id, after: nil) } label: {
                        Image(systemName: "plus").font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Signal.inkMuted)
                            .frame(width: 26, height: 24)
                            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised.opacity(0.6)))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("New slide at the end (Command-V pastes copied slides after the selected one)")
                }
                PillButton(title: "Edit") { edit(p) }
                    .help("Open this presentation in the editor")
            }
            .padding(.horizontal, 14).frame(height: 46)
            if open {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { controls(p); Spacer(minLength: 0) }
                    VStack(alignment: .leading, spacing: 6) { controls(p) }
                }
                .padding(.horizontal, 14).padding(.bottom, 10)
                .transition(.opacity)
            }
        }
        .font(Brand.font(12))
    }

    /// One quiet line of what the folded settings are: arrangement and key.
    private func summary(_ p: Presentation) -> String? {
        var parts: [String] = []
        if let a = p.arrangements.first(where: { $0.id == p.arrangementID }) { parts.append(a.name) }
        if let k = p.playKey ?? p.chartKey, p.groups.contains(where: { $0.slides.contains { $0.chords != nil } }) { parts.append("Key " + k) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func title(_ p: Presentation) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Caps(p.kind.rawValue)
            // Double-click the title to rename the presentation.
            RenamableName(id: p.id, name: p.name, font: Signal.subheading,
                          editing: Binding(get: { renamingTitle == p.id }, set: { renamingTitle = $0 ? p.id : nil }))
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { if renamingTitle != p.id, ui.allows(.editLibrary) { renamingTitle = p.id } }
                .help("Double-click to rename")
        }
    }

    @ViewBuilder private func controls(_ p: Presentation) -> some View {
        if p.kind == .song {
            // When the track plays: its words up from the top, or its blank intro until just before the first line
            //. Automatic: words from the top when the singing starts within 8 s.
            Menu {
                Picker("Intro", selection: Binding(get: { p.introMode ?? "" }, set: { v in
                    if var q = store.presentation(p.id) { q.introMode = v.isEmpty ? nil : v; store.update(q) }
                })) {
                    Text("Automatic").tag("")
                    Text("Words from the top").tag("words")
                    Text("Blank until sung").tag("blank")
                }.pickerStyle(.inline)
            } label: { Text(p.introMode == "words" ? "Intro: words" : p.introMode == "blank" ? "Intro: blank" : "Intro: auto") }
            .menuStyle(.borderlessButton).fixedSize()
            .help("With playback: show the first words from the start of the track, or the blank intro until just before the singing. Automatic goes straight to words when the singing starts within 8 seconds.")
        }
        if p.kind == .song {
            Button { timing = true } label: { Image(systemName: "timeline.selection") }
                .buttonStyle(.plain).help("Timing: see every slide on the track and nudge some or all earlier or later")
                .sheet(isPresented: $timing) { TimingEditor(presentationID: p.id) }
        }
        if p.kind == .song || !p.arrangements.isEmpty {
            Button { arranging = true } label: { Image(systemName: "list.bullet.rectangle") }
                .buttonStyle(.plain).help("Arrangements: the order the sections are sung")
                .sheet(isPresented: $arranging) { ArrangementSheet(presentationID: p.id) }
        }
        if !p.arrangements.isEmpty {
            Picker("", selection: Binding(get: { p.arrangementID }, set: { v in
                var c = p; c.arrangementID = v; store.update(c)
            })) {
                Text("Groups as written").tag(UUID?.none)
                ForEach(p.arrangements) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden().fixedSize().help("Arrangement")
        }
        ThemePicker(presentation: p) { v in
            guard ui.allows(.editSlides), var c = store.presentation(p.id) else { return }
            c.themeID = v; store.update(c)
        }
        .fixedSize()
        chordsMenu(p)
    }
}

struct SlideThumb: View {
    var ps: PlaySlide
    var theme: Theme
    var isLive: Bool
    var isAnnouncement = false
    var isNext = false
    var cueTime: Double? = nil          // its time in the song's track, when synced to playback
    var presentationID: UUID? = nil     // set where commands can be dropped on it
    var isSelected = false              // what Copy, Paste and New slide work from
    var takesCommands = true            // false where the grid's own drop takes them
    @State private var hovering = false
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            CanvasFit(transparent: true) { SlideCanvas(slide: ps.slide, theme: theme, showsSlideMedia: true) }
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay(alignment: .bottom) { ps.group.color.color.frame(height: 3) }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 4) {
                        if let m = ps.slide.media {
                            if MediaCheck.isMissing(m) {   // the file isn't where the slide expects it
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Signal.warning)
                                    .help("Missing: \(m.path). Settings, Library and Backups can find it.")
                            } else { Image(systemName: m.kind == .video ? "film" : (m.kind == .image ? "photo" : "video.fill")).help(m.name) }
                        }
                        if let a = ps.slide.audio {
                            if MediaCheck.isMissing(a) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Signal.warning).help("Missing: \(a.path)")
                            } else { Image(systemName: "music.note").help(a.name) }
                        }
                        if presentationID == nil, !ps.slide.actions.isEmpty { Image(systemName: "bolt.fill") }
                        if ps.slide.autoAdvance != nil { Image(systemName: "timer") }
                    }
                    .font(.system(size: 9)).foregroundStyle(.white.opacity(0.8)).padding(5)
                }
                .overlay(alignment: .topLeading) {
                    if let pid = presentationID { SlideActionBadges(presentationID: pid, slide: ps.slide).padding(4) }
                }
                .overlay {
                    if dropping {
                        RoundedRectangle(cornerRadius: 4).fill(Signal.accent.opacity(0.25))
                            .overlay(Image(systemName: "plus.circle.fill").font(.system(size: 26)).foregroundStyle(.white))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .stroke(isLive ? Signal.program : (isNext ? Signal.preview : (isSelected ? Signal.accentStrong : (hovering ? Signal.lineStrong : Signal.line))),
                            lineWidth: isLive || isSelected ? 2 : 1)
                    .padding(-2))
            HStack(spacing: 6) {
                Text("\(ps.index + 1)").font(Signal.mono(11, .medium)).foregroundStyle(isLive ? Signal.program : Signal.inkSubtle)
                Circle().fill(ps.group.color.color).frame(width: 6, height: 6)
                Text(ps.slide.label.isEmpty ? ps.group.name : ps.slide.label).font(Signal.sans(12, .semibold))
                    .foregroundStyle(isLive ? Signal.ink : Signal.inkMuted).lineLimit(1)
                Spacer(minLength: 0)
                if let t = cueTime, !isLive, !isNext {
                    Text(SyncTool.time(t)).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
                        .help("Fires at \(SyncTool.time(t)) in the track")
                }
                if isLive { Caps("On air", color: Signal.program) }
                else if isNext { Caps("Next", color: Signal.preview) }
            }
            .padding(.horizontal, 2)
        }
        .opacity(ps.slide.enabled ? 1 : 0.35)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .modifier(DropCommands(slideID: ps.slide.id, presentationID: takesCommands ? presentationID : nil, dropping: $dropping))
    }
}

extension RGBA {
    /// Midnight on light colors, Grey on dark ones.
    var textOn: Color {
        let lum = 0.2126 * r + 0.7152 * g + 0.0722 * b
        return lum > 0.6 ? Brand.midnight : .white
    }
}

/// Takes commands dropped on a slide, where there is a presentation to put them in.
struct DropCommands: ViewModifier {
    var slideID: UUID
    var presentationID: UUID?
    @Binding var dropping: Bool
    func body(content: Content) -> some View {
        if let pid = presentationID { content.takesCommands(slide: slideID, in: pid, targeted: $dropping) } else { content }
    }
}

// MARK: - Following the live slide

/// Keeps the live slide in view: the slide view
/// moves only when the live cell, with room for the row after it, is off
/// screen, and then only far enough to center it. The live cell carries an
/// AppKit anchor that asks its scroll view directly, since SwiftUI's frames
/// lag behind a scroll.
enum LiveFollow {
    /// The cue the anchor last brought into view, so a playlist can tell when
    /// the live cell isn't drawn yet and has to jump to its section first.
    @MainActor static var handled: Live.Cue?
    /// Whether the live cell was in view after the last step, for the self-test.
    @MainActor static var lastInView: Bool?

    @MainActor static func bringIntoView(_ v: NSView) -> Bool {
        guard let sv = v.enclosingScrollView, v.window != nil else { return false }
        let clip = sv.contentView
        let cell = v.convert(v.bounds, to: clip)
        let seen = clip.bounds
        // Room above it, and most of the row after it below (flipped or not).
        let below = cell.height * 0.6
        let want = clip.isFlipped
            ? CGRect(x: cell.minX, y: cell.minY - 6, width: cell.width, height: cell.height + 6 + below)
            : CGRect(x: cell.minX, y: cell.minY - below, width: cell.width, height: cell.height + 6 + below)
        if seen.minY <= want.minY && seen.maxY >= want.maxY { lastInView = true; return true }
        let docHeight = sv.documentView?.frame.height ?? clip.bounds.height
        let top = max(0, min(docHeight - seen.height, cell.midY - seen.height / 2))
        clip.scroll(to: NSPoint(x: seen.minX, y: top))
        sv.reflectScrolledClipView(clip)
        lastInView = true
        return true
    }
}

/// An invisible AppKit view behind the live cell.
private struct LiveAnchor: NSViewRepresentable {
    var cue: Live.Cue?
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ v: NSView, context: Context) {
        guard let cue, context.coordinator.cue != cue else { return }
        // A lazy grid draws the live cell afresh when the operator jumps near it.
        // A slide already brought into view once mustn't pull the view back to itself
        // then, or picking the song beside the live one landed on the live slide.
        let fresh = context.coordinator.cue == nil
        context.coordinator.cue = cue
        if fresh, LiveFollow.handled == cue { return }
        // After this render's layout, so the cell is where it will be.
        DispatchQueue.main.async { if LiveFollow.bringIntoView(v) { LiveFollow.handled = cue } }
    }
    func makeCoordinator() -> Box { Box() }
    final class Box { var cue: Live.Cue? }
}

extension View {
    /// The live cell keeps itself in view when it goes live.
    func followsLive(_ cue: Live.Cue?) -> some View {
        background { if let cue { LiveAnchor(cue: cue) } }
    }
}

/// How a click fires a slide. In Show mode it fires as the mouse goes down,
/// so a click that moves a little on its way up still counts
/// (a tap gesture drops those). Edit mode keeps the tap, beside drag-to-reorder.
private struct SlideClick: ViewModifier {
    var firesOnPress: Bool
    var action: () -> Void
    @State private var pressed = false
    func body(content: Content) -> some View {
        if firesOnPress {
            content.gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in if !pressed { pressed = true; action() } }
                .onEnded { _ in pressed = false })
        } else {
            content.onTapGesture(perform: action)
        }
    }
}
