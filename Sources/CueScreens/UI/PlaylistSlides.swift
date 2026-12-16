import SwiftUI

/// A playlist's slides in one scroll, item after item, as a run sheet:
/// scroll down through the whole service instead of picking each item to see
/// its slides. Headers sit between the presentations; placeholders are left out.
/// Picking an item in the sidebar or the service timeline scrolls to it, and
/// the view follows the live slide.
struct PlaylistSlides: View {
    var playlistID: UUID
    @Bindable var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        if let pl = store.playlist(playlistID) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        // Placeholders stay in the sidebar and timeline, where they're
                        // filled; here they'd only be empty space.
                        ForEach(Array(pl.items.enumerated()).filter { !$0.element.isPlaceholder }, id: \.element.id) { i, item in
                            row(pl, i, item).id(item.id)
                        }
                        if pl.items.isEmpty {
                            Text("This playlist is empty. Drag presentations onto it from the Library.")
                                .font(Signal.bodySm).foregroundStyle(Signal.inkSubtle).padding(24)
                        }
                    }
                    .padding(.bottom, 24)
                }
                .onAppear {
                    // Opening the playlist, or back from the editor: the item just picked
                    // (a click that closed the editor used to land on the live slide
                    // instead), else the live slide when it's in this playlist, else where
                    // the operator was.
                    if let id = ui.playlistScroll, pl.items.contains(where: { $0.id == id }) { settle(proxy, id, .top) }
                    else if let c = liveCell(pl) { toCell(proxy, c) }
                    else if let i = ui.itemIndex, pl.items.indices.contains(i) { settle(proxy, pl.items[i].id, .top) }
                    ui.playlistScroll = nil
                }
                .onChange(of: ui.playlistScrollTick) { _, _ in
                    guard let id = ui.playlistScroll else { return }
                    settle(proxy, id, .top)
                    ui.playlistScroll = nil
                }
                .onChange(of: live.slide) { _, _ in
                    // Stepping through a song moves the view only when the live slide
                    // leaves it; a jump to a section not yet drawn goes there first.
                    // Only for the slide that is still live. Fast Next presses left these
                    // checks a step behind: the anchor had handled the newer slide, so the stale
                    // one jumped the view back to the top of the song (first Sunday).
                    guard let cue = live.slide, liveCell(pl) != nil else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                        guard live.slide == cue, LiveFollow.handled != cue, let c = liveCell(pl) else { return }
                        toCell(proxy, c)
                    }
                }
            }
        }
    }

    /// The live slide, when it went live from this playlist: its item's row
    /// and its own cell inside that row.
    private func liveCell(_ pl: Playlist) -> (row: UUID, cell: String)? {
        guard let cue = live.slide, cue.playlistID == pl.id, let i = cue.itemIndex, pl.items.indices.contains(i),
              let p = store.presentation(cue.presentationID) else { return nil }
        let order = p.ordered()
        return order.indices.contains(cue.index) ? (pl.items[i].id, "\(i)-\(order[cue.index].id)") : nil
    }

    /// A slide's cell only exists once its section is drawn, so go to the
    /// section first, then to the slide.
    private func toCell(_ proxy: ScrollViewProxy, _ c: (row: UUID, cell: String)) {
        let cue = live.slide
        proxy.scrollTo(c.row, anchor: .top)
        // Once the section is drawn, center the slide; a second pass only if
        // the first landed short (rows above settled their heights). Both skip
        // once another slide has gone live, which follows itself.
        for delay in [0.1, 0.35] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if live.slide == cue { proxy.scrollTo(c.cell, anchor: .center) }
            }
        }
    }

    /// A lazy stack only knows the height of rows it has drawn, so a jump to a
    /// far section lands short. Scrolling again once those rows are drawn
    /// settles on the exact spot.
    private func settle<ID: Hashable>(_ proxy: ScrollViewProxy, _ id: ID, _ anchor: UnitPoint) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(id, anchor: anchor) }
        for delay in [0.15, 0.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { proxy.scrollTo(id, anchor: anchor) }
        }
    }

    @ViewBuilder private func row(_ pl: Playlist, _ i: Int, _ item: PlaylistItem) -> some View {
        switch item.kind {
        case .presentation(let pid):
            SlideGrid(presentationID: pid, playlistID: pl.id, item: i)
        case .header(let name):
            Text(name).font(Signal.sans(13, .bold))
                .foregroundStyle(item.color?.textOn ?? Signal.inkMuted)
                .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                .background(item.color?.color ?? Signal.surfaceHeader)
        case .placeholder:
            EmptyView()
        case .media(let m):
            HStack(spacing: 8) {
                Image(systemName: m.kind == .audio ? "waveform" : "film").foregroundStyle(Signal.inkMuted)
                Text(m.name).font(Signal.sans(13, .semibold))
                Spacer()
                PillButton(title: "Play", quiet: true, height: 24) { live.perform(.playMedia(m)) }
            }
            .padding(.horizontal, 14).frame(minHeight: 40)
            .overlay(alignment: .bottom) { Hairline() }
        }
    }
}

extension PlaylistItem {
    var isPlaceholder: Bool { if case .placeholder = kind { return true } else { return false } }
    var isHeader: Bool { if case .header = kind { return true } else { return false } }
}
