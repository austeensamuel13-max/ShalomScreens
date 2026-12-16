import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct Sidebar: View {
    @Bindable var ui = UIState.shared
    @FocusState private var searchFocused: Bool
    var store = Store.shared
    var live = Live.shared

    var body: some View {
        VStack(spacing: 0) {
            Segments(items: UIState.SidebarMode.visible.map { ($0, $0.rawValue) }, selection: $ui.sidebar,
                     spacing: UIState.SidebarMode.visible.count > 2 ? 10 : 20, size: UIState.SidebarMode.visible.count > 2 ? 10 : 11)
                .padding(.horizontal, UIState.SidebarMode.visible.count > 2 ? 12 : 16).padding(.top, 4)
                .background(Signal.surfaceHeader)
            GateChips(gates: [.serviceTab, .libraryTab])

            // The CueStack panel shares the column, below a switch.
            if ui.cueStackPanel {
                VSplitView {
                    content.frame(minHeight: 150)
                    CueStackPanel().frame(minHeight: 240, idealHeight: 460)
                }
            } else {
                content
                CueStackBar()
            }
        }
        .background(Brand.panel)
        .alert("Rename playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                let v = renameText.trimmingCharacters(in: .whitespaces)
                if let id = renaming?.id, !v.isEmpty {
                    store.editShow { s in if let i = s.playlists.firstIndex(where: { $0.id == id }) { s.playlists[i].name = v } }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .confirmationDialog("Delete \(deleting?.name ?? "this playlist")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete playlist", role: .destructive) {
                if let id = deleting?.id {
                    store.editShow { $0.playlists.removeAll { $0.id == id } }
                    if ui.playlistID == id { ui.playlistID = nil; ui.itemIndex = nil }
                }
                deleting = nil
            }
        } message: { Text("Its songs and slides stay in the Library.") }
        .confirmationDialog("Delete \(bulkDelete.map(describe) ?? "")?",
                            isPresented: Binding(get: { bulkDelete != nil }, set: { if !$0 { bulkDelete = nil } })) {
            Button("Delete", role: .destructive) {
                if let items = bulkDelete { deleteAll(items) }
                bulkDelete = nil
            }
        } message: {
            let (pls, ps) = bulkDelete.map(ids) ?? ([], [])
            Text([pls.isEmpty ? nil : "Songs and slides in the playlists stay in the Library.",
                  ps.isEmpty ? nil : "Presentations move to the Trash and come out of any playlist they are in."]
                .compactMap { $0 }.joined(separator: " "))
        }
        .alert("Shalom Screens", isPresented: Binding(get: { report != nil }, set: { if !$0 { report = nil } })) {
            Button("OK") { report = nil }
        } message: { Text(report ?? "") }
        .confirmationDialog("Delete \(deletingPresentation?.name ?? "this presentation")?",
                            isPresented: Binding(get: { deletingPresentation != nil }, set: { if !$0 { deletingPresentation = nil } })) {
            Button("Delete", role: .destructive) {
                if let id = deletingPresentation?.id {
                    if ui.presentationID == id { ui.presentationID = nil }
                    store.delete(id)
                }
                deletingPresentation = nil
            }
        } message: {
            let inside = deletingPresentation.map { p in
                store.show.playlists.filter { pl in pl.items.contains { if case .presentation(p.id) = $0.kind { return true }; return false } }.map(\.name)
            } ?? []
            Text(inside.isEmpty ? "It moves to the Trash."
                 : "It moves to the Trash and comes out of \(inside.count == 1 ? "the playlist" : "these playlists"): \(inside.joined(separator: ", ")).")
        }
    }

    @ViewBuilder private var content: some View {
        switch ui.sidebar {
        case .library: library
        case .playlists: playlists
        case .looks: LooksSidebar()
        case .canvases: CanvasSidebar()
        }
    }

    // MARK: Library

    private var filtered: [Presentation] {
        let q = ui.search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.presentations }
        return store.presentations.filter {
            $0.name.localizedCaseInsensitiveContains(q) ||
            $0.groups.contains { g in g.slides.contains { $0.plainText.localizedCaseInsensitiveContains(q) } }
        }
    }

    private var filteredPlaylists: [Playlist] {
        let q = ui.search.trimmingCharacters(in: .whitespaces)
        let all = store.numberedPlaylists                       // newest first, numbered
        return q.isEmpty ? all : all.filter { $0.name.localizedCaseInsensitiveContains(q) }
    }

    /// A Library section folds away; which are folded is kept between launches.
    private func expanded(_ key: String) -> Binding<Bool> {
        Binding(get: { !ui.collapsed.contains(key) || !ui.search.isEmpty },
                set: { open in if open { ui.collapsed.remove(key) } else { ui.collapsed.insert(key) } })
    }

    private typealias Pick = LibraryPick

    private var library: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Brand.dim)
                TextField("Search playlists, songs and text", text: $ui.search).textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onChange(of: ui.focusSearch) { searchFocused = true }
                    .onAppear { if ui.focusSearch > 0 { DispatchQueue.main.async { searchFocused = true } } }
                    .onExitCommand { ui.search = ""; searchFocused = false }
            }
            .font(Signal.body)
            .padding(.horizontal, 12).frame(height: Signal.controlMD)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised))
            .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.lineStrong))
            .padding(16)

            // Several can be picked with Command or Shift, to export, delete
            // or change them together. A click on a presentation opens it; a click on a
            // playlist only selects it, and a double-click or Return runs it.
            List(selection: Binding<Set<Pick>>(
                get: { picks },
                set: { new in
                    picks = new
                    guard new.count == 1, let only = new.first,
                          NSEvent.modifierFlags.intersection([.command, .shift]).isEmpty else { return }
                    switch only {
                    case .presentation(let id): select(id, playlist: nil, item: nil)
                    case .playlist: break
                    }
                })) {
                // Every playlist built, so any of them can be looked at or run.
                let playlists = filteredPlaylists
                if !playlists.isEmpty || ui.search.isEmpty {
                    Section(isExpanded: expanded("playlists")) {
                        ForEach(playlists) { pl in
                            playlistLibraryRow(pl).tag(Pick.playlist(pl.id))
                        }
                    } header: {
                        sectionHeader("Playlists", count: ui.search.isEmpty ? store.show.playlists.count : playlists.count, kind: nil)
                    }
                }
                ForEach(PresentationKind.allCases, id: \.self) { kind in
                    let items = filtered.filter { $0.kind == kind }
                    if !items.isEmpty || ui.search.isEmpty {
                        Section(isExpanded: expanded(kind.rawValue)) {
                            ForEach(items) { p in
                                row(p).tag(Pick.presentation(p.id))
                                    .draggable(p.id.uuidString)
                            }
                        } header: {
                            sectionHeader(kind.plural, count: ui.search.isEmpty ? store.presentations.filter { $0.kind == kind }.count : items.count, kind: kind)
                        }
                    }
                }
                // A search that finds nothing says so, instead of an empty pane.
                if !ui.search.trimmingCharacters(in: .whitespaces).isEmpty, playlists.isEmpty, filtered.isEmpty {
                    Text("No matches for \"\(ui.search.trimmingCharacters(in: .whitespaces))\"")
                        .font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
                        .padding(.vertical, 8)
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: Pick.self) { items in pickMenu(items) } primaryAction: { items in
                if items.count == 1, case .playlist(let id) = items.first { runPlaylist(id) }
                // A double-click on a song or presentation renames it in place.
                if items.count == 1, case .presentation(let id) = items.first, ui.allows(.editLibrary) { renamingPresentation = id }
            }
            .onDeleteCommand { if !picks.isEmpty, ui.allows(.editLibrary) { bulkDelete = picks } }
            .onChange(of: ui.presentationID, initial: true) { _, id in
                // Follows what is open elsewhere, unless several are picked here.
                if picks.count <= 1 { picks = id.map { [.presentation($0)] } ?? [] }
            }
            .onChange(of: store.presentations.count) { prunePicks() }
            .onChange(of: store.show.playlists.count) { prunePicks() }
            .dropDestination(for: URL.self) { urls, _ in
                guard ui.allows(.editLibrary) else { return false }
                Task { @MainActor in
                    let r = await Importer.run(urls)
                    // Open what came in, and say so when something did not.
                    if let first = r.addedIDs.first { select(first, playlist: nil, item: nil) }
                    if !r.failed.isEmpty || !r.notes.isEmpty || (r.added.isEmpty && r.playlists.isEmpty) {
                        report = Importer.summary(r) + ((r.failed + r.notes).isEmpty ? "" : "\n\n" + (r.failed + r.notes).joined(separator: "\n"))
                    } else if !r.playlists.isEmpty {
                        report = Importer.summary(r)
                    }
                }
                return true
            }
            .showGate(.editLibrary, disables: false)

            HStack {
                Menu {
                    ForEach(PresentationKind.allCases, id: \.self) { k in
                        Button { newPresentation(k) } label: { Label("New \(k.title)", systemImage: k.icon) }
                    }
                    Divider()
                    Button("New playlist") { newPlaylist() }
                } label: { Image(systemName: "plus") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("New song, message, announcement, scripture, other or playlist")
                Button { if ui.allows(.editLibrary) { ui.showImport = true } } label: { Image(systemName: "square.and.arrow.down") }
                    .help("Import ProPresenter, text, ChordPro or OpenLyrics files, pictures, PDFs and exported playlists")
                Button { export(picks) } label: { Image(systemName: "square.and.arrow.up") }
                    .disabled(picks.isEmpty)
                    .help("Export the selected playlists and presentations, with their media, to open in Shalom Screens on another Mac")
                Spacer()
                Text("\(store.presentations.count)").font(Brand.font(11)).foregroundStyle(Brand.dim)
            }
            .buttonStyle(.borderless)
            .padding(10)
        }
    }

    /// A section's name, its count, and for a type its theme and a + to make one.
    private func sectionHeader(_ title: String, count: Int, kind: PresentationKind?) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Text("\(count)").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
            Spacer()
            if let kind {
                Menu {
                    Picker("Theme for \(kind.plural.lowercased())", selection: Binding(
                        get: { store.show.typeThemes?[kind.rawValue] },
                        set: { v in if ui.allows(.editLibrary) { store.setTypeTheme(kind, v) } })) {
                        ForEach(store.show.themes) { Text($0.name).tag(Optional($0.id)) }
                    }
                    .pickerStyle(.inline)
                    Divider()
                    Button("Edit themes…") { DesignWindow.open(.themes(store.typeTheme(kind)?.id)) }
                } label: {
                    Text(store.typeTheme(kind)?.name ?? "No theme").font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("\(kind.plural) show with this theme unless one picks its own")
            }
            Button { kind.map(newPresentation) ?? newPlaylist() } label: { Image(systemName: "plus").font(.system(size: 10, weight: .semibold)) }
                .buttonStyle(.plain).foregroundStyle(Signal.inkMuted)
                .help(kind.map { "New \($0.title.lowercased())" } ?? "New playlist")
        }
    }

    private func row(_ p: Presentation) -> some View {
        HStack(spacing: 8) {
            Circle().fill(live.slide?.presentationID == p.id || live.announcement?.presentationID == p.id ? Brand.refresh : .clear).frame(width: 6, height: 6)
            // Double-click the name (or right-click, Rename) to rename it.
            RenamableName(id: p.id, name: p.name, font: Brand.font(13, .medium),
                          editing: Binding(get: { renamingPresentation == p.id },
                                           set: { renamingPresentation = $0 ? p.id : nil }))
                // The list's own double-click action doesn't reach a presentation (its first click opens it and the
                // list redraws), so the name takes the double-click itself, alongside the list's single click.
                .simultaneousGesture(TapGesture(count: 2).onEnded {
                    if renamingPresentation != p.id, ui.allows(.editLibrary) { renamingPresentation = p.id }
                })
            Spacer()
            if p.themeID != nil {
                Image(systemName: "paintbrush").font(.system(size: 9)).foregroundStyle(Signal.inkSubtle)
                    .help("Its own theme: \(store.theme(for: p).name)")
            }
        }
    }

    private func playlistLibraryRow(_ pl: Playlist) -> some View {
        let running = (ui.playlistID ?? store.currentPlaylist?.id) == pl.id
        let onAir = live.slide?.playlistID == pl.id
        return HStack(spacing: 8) {
            Circle().fill(onAir ? Signal.program : .clear).frame(width: 6, height: 6)
            Text("\(store.playlistNumber(pl.id) ?? 0)").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
                .frame(minWidth: 14, alignment: .trailing)
                .help("Playlist \(store.playlistNumber(pl.id) ?? 0) for MIDI and remote control: the newest playlist is always 1")
            Image(systemName: "list.bullet.rectangle").font(.system(size: 11)).foregroundStyle(running ? Signal.accent : Signal.inkSubtle)
            Text(pl.name).font(Brand.font(13, running ? .semibold : .medium)).lineLimit(1)
                .foregroundStyle(running ? Signal.accent : Signal.ink)
            Spacer()
            if let d = pl.date { Text(d, format: .dateTime.month(.abbreviated).day()).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle) }
            Text("\(pl.items.filter { !$0.isHeader }.count)").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle)
        }
        .help(running ? "Running in Service" : "Double-click to run in Service")
    }

    /// Makes a playlist the one Service and the timeline run, and shows it.
    private func runPlaylist(_ id: UUID) {
        guard ui.playlistID != id || ui.sidebar != .playlists else { return }
        guard ui.allows(.switchPlaylist) else { return }
        ui.playlistID = id; ui.itemIndex = nil
        ui.sidebar = .playlists
    }

    @State private var picks: Set<Pick> = []
    @State private var bulkDelete: Set<Pick>?
    @State private var report: String?
    @State private var renaming: Playlist?
    @State private var renameText = ""
    @State private var renamingPresentation: UUID?
    @State private var deleting: Playlist?
    @State private var deletingPresentation: Presentation?

    @ViewBuilder private func playlistMenu(_ pl: Playlist) -> some View {
        Button("Run in Service") { runPlaylist(pl.id) }
        Button("Rename…") { if ui.allows(.editLibrary) { renameText = pl.name; renaming = pl } }
        Button("Duplicate") {
            guard ui.allows(.editLibrary) else { return }
            var c = pl; c.id = UUID(); c.name += " copy"; c.directorSetlistID = nil
            c.items = c.items.map { var i = $0; i.id = UUID(); return i }
            store.editShow { $0.playlists.append(c) }
        }
        Button("Export…") { export([.playlist(pl.id)]) }
        Divider()
        Button("Delete…", role: .destructive) { if ui.allows(.editLibrary) { deleting = pl } }
    }

    @ViewBuilder private func libraryMenu(_ p: Presentation) -> some View {
        Button("Rename") { if ui.allows(.editLibrary) { renamingPresentation = p.id } }
        Menu("Add to playlist") {
            ForEach(store.show.playlists) { pl in
                Button(pl.name) {
                    guard ui.allows(.editPlaylist) else { return }
                    store.editShow { s in
                        if let i = s.playlists.firstIndex(where: { $0.id == pl.id }) {
                            s.playlists[i].items.append(PlaylistItem(kind: .presentation(p.id)))
                        }
                    }
                }
            }
        }
        typeMenu(p)
        Button("Duplicate") {
            guard ui.allows(.editLibrary) else { return }
            var c = p; c.id = UUID(); c.name += " copy"
            store.update(c)
        }
        Button("Export…") { export([.presentation(p.id)]) }
        Divider()
        Button("Delete…", role: .destructive) {
            guard ui.allows(.editLibrary) else { return }
            deletingPresentation = p
        }
    }

    // MARK: Several at once

    private func ids(_ items: Set<Pick>) -> (playlists: [Playlist], presentations: [Presentation]) { LibraryPicks.resolve(items) }

    private func count(_ n: Int, _ one: String) -> String { n == 1 ? "1 \(one)" : "\(n) \(one)s" }

    private func describe(_ items: Set<Pick>) -> String {
        let (pls, ps) = ids(items)
        return [pls.isEmpty ? nil : count(pls.count, "playlist"), ps.isEmpty ? nil : count(ps.count, "presentation")]
            .compactMap { $0 }.joined(separator: " and ")
    }

    @ViewBuilder private func pickMenu(_ items: Set<Pick>) -> some View {
        if items.count == 1, let only = items.first {
            switch only {
            case .playlist(let id): if let pl = store.playlist(id) { playlistMenu(pl) }
            case .presentation(let id): if let p = store.presentation(id) { libraryMenu(p) }
            }
        } else if !items.isEmpty {
            let (pls, ps) = ids(items)
            if !ps.isEmpty {
                Menu("Add \(count(ps.count, "presentation")) to playlist") {
                    ForEach(store.show.playlists) { pl in
                        Button(pl.name) {
                            guard ui.allows(.editPlaylist) else { return }
                            store.editShow { s in
                                if let i = s.playlists.firstIndex(where: { $0.id == pl.id }) {
                                    s.playlists[i].items += ps.map { PlaylistItem(kind: .presentation($0.id)) }
                                }
                            }
                        }
                    }
                }
                Menu("Type") {
                    ForEach(PresentationKind.allCases, id: \.self) { k in
                        Button { ps.forEach { setType($0.id, k) } } label: {
                            if ps.allSatisfy({ $0.kind == k }) { Label(k.title, systemImage: "checkmark") } else { Text(k.title) }
                        }
                    }
                }
            }
            if !pls.isEmpty {
                Button("Duplicate \(count(pls.count, "playlist"))") { duplicate(pls) }
                if pls.count > 1 {
                    Button("Combine into one playlist") { combine(pls) }
                }
            }
            Button("Export \(describe(items))…") { export(items) }
            Divider()
            Button("Delete \(describe(items))…", role: .destructive) { if ui.allows(.editLibrary) { bulkDelete = items } }
        }
    }

    private func duplicate(_ pls: [Playlist]) {
        guard ui.allows(.editLibrary) else { return }
        LibraryPicks.duplicate(pls)
    }

    private func combine(_ pls: [Playlist]) {
        guard ui.allows(.editLibrary) else { return }
        picks = [.playlist(LibraryPicks.combine(pls))]
    }

    private func deleteAll(_ items: Set<Pick>) {
        guard ui.allows(.editLibrary) else { return }
        LibraryPicks.delete(items)
        picks = []
    }

    private func prunePicks() {
        let keep = picks.filter {
            switch $0 {
            case .playlist(let id): store.playlist(id) != nil
            case .presentation(let id): store.presentation(id) != nil
            }
        }
        if keep != picks { picks = keep }
    }

    /// Saves the picked playlists and presentations, with every song a playlist
    /// uses and all their media, as one .cuescreens file.
    private func export(_ items: Set<Pick>) {
        let (pls, ps) = ids(items)
        guard !pls.isEmpty || !ps.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: LibraryBundle.fileExtension) ?? .zip]
        panel.nameFieldStringValue = (pls.count + ps.count == 1 ? (pls.first?.name ?? ps.first?.name ?? "Shalom Screens") : "Shalom Screens export")
            + "." + LibraryBundle.fileExtension
        panel.message = "Open this file in Shalom Screens on another Mac: drop it on the Library, or use Import."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let r = try LibraryBundle.export(playlists: pls, presentations: ps, to: url)
            var text = "Saved \(url.lastPathComponent): " + [r.playlists.isEmpty ? nil : count(r.playlists.count, "playlist"),
                                                             count(r.added.count, "presentation")].compactMap { $0 }.joined(separator: " and ") + "."
            if !r.missing.isEmpty {
                text += "\n\nThese files were missing and are not in it:\n" + r.missing.map { ($0 as NSString).lastPathComponent }.joined(separator: "\n")
            }
            if !r.notes.isEmpty {
                text += "\n\nCheck on the other Mac before the service:\n" + r.notes.joined(separator: "\n")
            }
            report = text
        } catch {
            report = "Could not export: \(error.localizedDescription)"
        }
    }

    /// Change type, from the Library or the Service list. An announcement
    /// plays on the Announcements layer; the rest on the Slide layer.
    @ViewBuilder func typeMenu(_ p: Presentation) -> some View {
        Menu("Type") {
            ForEach(PresentationKind.allCases, id: \.self) { k in
                Button { setType(p.id, k) } label: {
                    if p.kind == k { Label(k.title, systemImage: "checkmark") } else { Text(k.title) }
                }
            }
        }
    }

    private func setType(_ id: UUID, _ k: PresentationKind) {
        guard ui.allows(.editLibrary), var c = store.presentation(id), c.kind != k else { return }
        c.kind = k
        if k == .announcement { c.loops = true }
        store.update(c)
    }

    private func newPresentation(_ kind: PresentationKind) { NewItems.presentation(kind) }
    private func newPlaylist() { NewItems.playlist() }

    func select(_ id: UUID?, playlist: UUID?, item: Int?) {
        if id != ui.presentationID { ui.editing = false }
        ui.presentationID = id
        ui.playlistID = playlist ?? ui.playlistID
        ui.itemIndex = item
    }

    // MARK: Playlists

    @State private var openPlaylist: UUID?

    private var playlists: some View {
        VStack(spacing: 0) {
            ServiceHeader(current: currentPlaylist,
                          pick: { v in if ui.allows(.switchPlaylist) { ui.playlistID = v; ui.itemIndex = nil } })
                .showGate(.switchPlaylist, compact: true)
                .padding(.horizontal, 14).padding(.top, 8).padding(.bottom, 14)   // room to breathe
            if ui.playlistBinOpen {
                PlaylistBin(current: currentPlaylist?.id,
                            pick: { v in if ui.allows(.switchPlaylist) { ui.playlistID = v; ui.itemIndex = nil } },
                            addHeader: { editPlaylist { $0.items.append(PlaylistItem(kind: .header("Header"))) } },
                            addPlaceholder: { editPlaylist { $0.items.append(PlaylistItem(kind: .placeholder("Placeholder"))) } },
                            delete: { pl in if ui.allows(.editLibrary) { deleting = pl } })
                    .transition(.opacity)
            }
            Hairline()

            if let pl = currentPlaylist {
                // Native selection, not a tap handler: in a reorderable list a
                // tap can be taken for the start of a drag and lost.
                List(selection: Binding<UUID?>(
                    get: { ui.playlistID == pl.id ? ui.itemIndex.flatMap { pl.items.indices.contains($0) ? pl.items[$0].id : nil } : nil },
                    set: { id in
                        guard let i = pl.items.firstIndex(where: { $0.id == id }) else { return }
                        tapItem(pl, i, pl.items[i])
                    })) {
                    ForEach(Array(pl.items.enumerated()), id: \.element.id) { i, item in
                        // Every item numbered, headers too.
                        // No numbers; sections as a coloured dot and caps, items with a type icon.
                        playlistRow(pl, i, item)
                        .padding(.top, item.isHeader ? 8 : 0)
                        .listRowBackground(isLive(pl, i) ? RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.program.opacity(0.16)).padding(.horizontal, 6) : nil)
                            .tag(item.id)
                            .contextMenu {
                                if case .header = item.kind {
                                    Menu("Header color") {
                                        ForEach(HeaderColors.presets, id: \.0) { name, c in
                                            Button { editItem(item.id) { $0.color = c } } label: {
                                                Label { Text(name) } icon: { Image(nsImage: ColorSwatch.image(c)) }
                                            }
                                        }
                                        Divider()
                                        Button {
                                            let id = item.id
                                            HeaderColorPanel.open(item.color ?? HeaderColors.fallback) { c in
                                                editPlaylist { pl in if let j = pl.items.firstIndex(where: { $0.id == id }) { pl.items[j].color = c } }
                                            }
                                        } label: { Label("Custom color…", systemImage: "paintpalette") }
                                        Button { editItem(item.id) { $0.color = nil } } label: {
                                            Label { Text("No color") } icon: { Image(nsImage: ColorSwatch.image(nil)) }
                                        }
                                    }
                                    Divider()
                                }
                                if case .presentation(let pid) = item.kind, let p = store.presentation(pid) { typeMenu(p) }
                                Button("Remove from playlist", role: .destructive) { let id = item.id; editPlaylist { $0.items.removeAll { $0.id == id } } }
                            }
                    }
                    .onMove { from, to in editPlaylist { $0.items.move(fromOffsets: from, toOffset: to) } }
                }
                .listStyle(.sidebar)
                .scrollContentBackground(.hidden)
                .contentMargins(.top, 8, for: .scrollContent)
                .showGate(.editPlaylist, disables: false)
                .dropDestination(for: String.self) { strings, _ in
                    guard ui.allows(.editPlaylist) else { return false }
                    let ids = strings.compactMap(UUID.init(uuidString:)).filter { store.presentation($0) != nil }
                    editPlaylist { pl in pl.items += ids.map { PlaylistItem(kind: .presentation($0)) } }
                    return !ids.isEmpty
                }
                if pl.items.isEmpty {
                    Text("Drag songs here from the Library").font(Brand.font(11)).foregroundStyle(Brand.dim).padding(8)
                }
            } else {
                Spacer()
            }
        }
        .onAppear { if ui.playlistID == nil { ui.playlistID = store.currentPlaylist?.id } }
    }

    private var currentPlaylist: Playlist? {
        store.playlist(ui.playlistID) ?? store.currentPlaylist
    }

    private func editPlaylist(_ body: (inout Playlist) -> Void) {
        guard let id = currentPlaylist?.id, ui.allows(.editPlaylist) else { return }
        store.editShow { s in
            if let i = s.playlists.firstIndex(where: { $0.id == id }) { body(&s.playlists[i]) }
        }
    }

    /// Edits one item, found by its id when the edit lands: the list may have been
    /// reordered or synced since the row was drawn. Nothing happens when it is gone.
    private func editItem(_ id: UUID, _ body: (inout PlaylistItem) -> Void) {
        editPlaylist { pl in if let j = pl.items.firstIndex(where: { $0.id == id }) { body(&pl.items[j]) } }
    }

    private func tapItem(_ pl: Playlist, _ i: Int, _ item: PlaylistItem) {
        if !item.isPlaceholder { ui.playlistScroll = item.id }   // placeholders aren't in the slide area
        switch item.kind {
        case .presentation(let pid): select(pid, playlist: pl.id, item: i)
        case .media(let m): live.perform(.playMedia(m))
        case .header, .placeholder: break
        }
    }

    @ViewBuilder private func playlistRow(_ pl: Playlist, _ i: Int, _ item: PlaylistItem) -> some View {
        switch item.kind {
        case .header(let name):
            // A colored band; right-click to change the color.
            HeaderBand(name: Binding(get: { name }, set: { v in editItem(item.id) { $0.kind = .header(v) } }), color: item.color)
        case .placeholder(let name):
            PlaceholderRow(name: Binding(get: { name }, set: { v in editItem(item.id) { $0.kind = .placeholder(v) } })) { ids in
                // A presentation dropped on a placeholder takes its place.
                guard let id = ids.first else { return false }
                editItem(item.id) { $0.kind = .presentation(id) }
                return true
            }
        case .presentation(let pid):
            let on = isLive(pl, i)
            let next = !on && nextItem(pl) == i
            let selected = ui.playlistID == pl.id && ui.itemIndex == i
            let p = store.presentation(pid)
            HStack(spacing: 9) {
                Image(systemName: Self.icon(p)).font(.system(size: 12))
                    .foregroundStyle(on ? Signal.program : next ? Signal.success : Signal.inkSubtle).frame(width: 16)
                Text(item.label ?? p?.name ?? "Missing presentation")
                    .font(Signal.sans(13, selected || on ? .semibold : .regular))
                    .foregroundStyle(selected ? Signal.accent : Signal.ink).lineLimit(1)
                Spacer(minLength: 4)
                if on, let p, let cue = live.slide {
                    Text("\(cue.index + 1)/\(p.ordered().count)").font(Signal.mono(10, .semibold)).foregroundStyle(Signal.program)
                } else if next {
                    Text("Next").font(Signal.sans(10, .semibold)).foregroundStyle(Signal.success)
                }
            }
            .padding(.vertical, 2)
        case .media(let m):
            HStack(spacing: 9) {
                Image(systemName: m.kind == .audio ? "speaker.wave.2" : "film").font(.system(size: 12)).foregroundStyle(Signal.inkSubtle).frame(width: 16)
                Text(m.name).font(Signal.sans(13)).lineLimit(1)
            }
        }
    }

    private func isLive(_ pl: Playlist, _ i: Int) -> Bool { live.slide?.playlistID == pl.id && live.slide?.itemIndex == i }

    /// The next presentation after the live one in this playlist.
    private func nextItem(_ pl: Playlist) -> Int? {
        guard live.slide?.playlistID == pl.id, let i = live.slide?.itemIndex else { return nil }
        for j in pl.items.indices where j > i { if case .presentation = pl.items[j].kind { return j } }
        return nil
    }

    static func icon(_ p: Presentation?) -> String {
        guard let p else { return "questionmark.square.dashed" }
        switch p.kind {
        case .song: return "music.note"
        case .message: return "text.book.closed"
        case .announcement: return "megaphone"
        case .scripture: return "book"
        case .other:
            let s = p.groups.flatMap(\.slides)
            if s.contains(where: { $0.media?.kind == .video }) { return "film" }
            if s.contains(where: { $0.media != nil }) { return "photo" }
            return "rectangle.on.rectangle"
        }
    }
}

/// The service at the top of the sidebar: its date, what it is, arrows to the services before
/// and after, and the date as a menu of upcoming and past services (and playlists with no date).
struct ServiceHeader: View {
    var current: Playlist?
    var pick: (UUID) -> Void
    var store = Store.shared
    @Bindable var ui = UIState.shared

    private var dated: [Playlist] { store.show.playlists.filter { $0.date != nil }.sorted { $0.date! < $1.date! } }
    private var today: Date { Calendar.current.startOfDay(for: Date()) }

    static func dateText(_ d: Date) -> String {
        let f = DateFormatter(); f.dateFormat = "EEE, MMM d"
        if !Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year) { f.dateFormat = "EEE, MMM d, yyyy" }
        return f.string(from: d)
    }

    private func when(_ d: Date) -> String? {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "today" }
        if cal.isDate(d, equalTo: Date(), toGranularity: .weekOfYear) || (d > Date() && d.timeIntervalSinceNow < 6 * 86400) { return "this week" }
        return nil
    }

    private func subtitle(_ p: Playlist) -> String {
        var parts: [String] = []
        let long = p.date.map { d -> String in let f = DateFormatter(); f.dateStyle = .long; return f.string(from: d) }
        if p.date == nil || p.name != long { parts.append(p.name) }
        else { parts.append("\(p.items.filter { !$0.isHeader && !$0.isPlaceholder }.count) items") }
        if let d = p.date, let w = when(d) { parts.append(w) }
        return parts.joined(separator: " · ")
    }

    private func step(_ by: Int) -> Playlist? {
        let list = dated
        guard let c = current, let i = list.firstIndex(where: { $0.id == c.id }) else { return by > 0 ? list.first { $0.date! >= today } : list.last }
        return list.indices.contains(i + by) ? list[i + by] : nil
    }

    var body: some View {
        HStack(spacing: 10) {
            Button { withAnimation(.easeOut(duration: 0.15)) { ui.playlistBinOpen.toggle() } } label: {
                Image(systemName: "sidebar.squares.left").font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ui.playlistBinOpen ? Signal.accent : Signal.inkMuted)
                    .frame(width: 26, height: 26)
                    .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(ui.playlistBinOpen ? Signal.accent.opacity(0.14) : Signal.surfaceRaised.opacity(0.6)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(ui.playlistBinOpen ? "Hide the playlists (Option Command 0)" : "Show the playlists (Option Command 0)")
            VStack(alignment: .leading, spacing: 3) {
                Text(current.map { p in p.date.map(Self.dateText) ?? p.name } ?? "No service")
                    .font(Signal.sans(15, .semibold)).foregroundStyle(Signal.ink).lineLimit(1)
                if let c = current {
                    Text(subtitle(c)).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture { withAnimation(.easeOut(duration: 0.15)) { ui.playlistBinOpen.toggle() } }
            .help(ui.playlistBinOpen ? "Click to hide the playlists" : "Click to show the playlists and pick another service")
            HStack(spacing: 4) {
                arrow("chevron.left", step(-1), "Service before")
                arrow("chevron.right", step(1), "Service after")
            }
        }
    }

    private func arrow(_ icon: String, _ target: Playlist?, _ help: String) -> some View {
        Button { if let t = target { pick(t.id) } } label: {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                .foregroundStyle(target == nil ? Signal.inkSubtle.opacity(0.4) : Signal.inkMuted)
                .frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised.opacity(0.6)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(target.map { help + ": " + ($0.date.map(Self.dateText) ?? $0.name) } ?? help)
    }
}

/// Header colors to pick from: a light blue (the default) and
/// the group colors.
enum HeaderColors {
    static let fallback = RGBA(hex: "#CAE7F9")!
    static let presets: [(String, RGBA)] = [
        ("Light blue", fallback),
        ("Blue", RGBA(hex: "#4FA9E4")!), ("Teal", RGBA(hex: "#4FD8C4")!), ("Green", RGBA(hex: "#6CCB6A")!),
        ("Amber", RGBA(hex: "#F2B84B")!), ("Orange", RGBA(hex: "#F2913B")!), ("Red", RGBA(hex: "#FF6B5E")!),
        ("Pink", RGBA(hex: "#F27AB4")!), ("Purple", RGBA(hex: "#9B7BE0")!), ("Grey", RGBA(hex: "#A7B1BC")!),
    ]
}

/// A placeholder in a playlist: a dashed slot with a name you can change.
/// Drop a presentation from the Library on it to fill it.
struct PlaceholderRow: View {
    @Binding var name: String
    var fill: ([UUID]) -> Bool
    @State private var targeted = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "rectangle.dashed").font(.system(size: 11)).foregroundStyle(Signal.inkSubtle)
            TextField("Placeholder", text: $name).textFieldStyle(.plain)
                .font(Signal.sans(13).italic()).foregroundStyle(Signal.inkMuted)
        }
        .padding(.horizontal, 8).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(targeted ? Signal.accentSoft : .clear))
        .overlay(RoundedRectangle(cornerRadius: Signal.rSM)
            .strokeBorder(targeted ? Signal.accent : Signal.lineStrong, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
        .dropDestination(for: String.self) { strings, _ in
            fill(strings.compactMap(UUID.init(uuidString:)).filter { Store.shared.presentation($0) != nil })
        } isTargeted: { targeted = $0 }
        .help("A slot to fill later. Drop a presentation here from the Library.")
    }
}

/// The Mac's color panel for one header at a time.
@MainActor
final class HeaderColorPanel: NSObject {
    private static let shared = HeaderColorPanel()
    private var apply: ((RGBA) -> Void)?

    static func open(_ start: RGBA, apply: @escaping (RGBA) -> Void) {
        let panel = NSColorPanel.shared
        shared.apply = nil                       // setting the start color mustn't write it back
        panel.color = NSColor(start.color)
        shared.apply = apply
        panel.setTarget(shared)
        panel.setAction(#selector(changed(_:)))
        panel.showsAlpha = false
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func changed(_ sender: NSColorPanel) {
        apply?(RGBA(Color(nsColor: sender.color)))
    }
}

/// Small circles in a color, drawn as real images so menus show the color
/// (macOS tints plain symbol images in menus to one color), as CueStack does.
/// Nil draws an empty ring, for No color.
@MainActor
enum ColorSwatch {
    private static var cache: [String: NSImage] = [:]

    static func image(_ c: RGBA?, size: CGFloat = 12) -> NSImage {
        let key = c?.hexString ?? "none"
        if let i = cache[key] { return i }
        let img = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            let path = NSBezierPath(ovalIn: rect.insetBy(dx: 1, dy: 1))
            if let c {
                NSColor(c.color).setFill()
                path.fill()
            } else {
                NSColor(Signal.inkSubtle).setStroke()
                path.lineWidth = 1.2
                path.stroke()
            }
            return true
        }
        img.isTemplate = false
        cache[key] = img
        return img
    }
}

/// A playlist header: its name on a colored band. Plain text, so it sizes to
/// the letters (a text field in the list kept a fixed height and cut off
/// letters below the line); double-click to rename it.
struct HeaderBand: View {
    @Binding var name: String
    var color: RGBA?
    @State private var editing = false
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        Group {
            if editing {
                TextField("Header", text: $draft)
                    .textFieldStyle(.plain)
                    .focused($focused)
                    .onSubmit(finish)
                    .onChange(of: focused) { _, f in if !f { finish() } }
                    .onAppear { focused = true }
            } else {
                Text(name.isEmpty ? "Header" : name).lineLimit(1)
            }
        }
        .font(Signal.sans(10, .bold)).tracking(0.8).textCase(.uppercase).foregroundStyle(Signal.inkMuted)
        .padding(.leading, 14).padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) { Circle().fill(color?.color ?? Signal.inkSubtle).frame(width: 6, height: 6) }   // a dot, not a band
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { draft = name; editing = true }
        .help("Double-click to rename. Right-click for the header color.")
    }

    private func finish() {
        guard editing else { return }
        editing = false
        let v = draft.trimmingCharacters(in: .whitespaces)
        if !v.isEmpty { name = v }
    }
}

/// New playlist and new presentations, from the sidebar's + menus and the File menu.
@MainActor
enum NewItems {
    static var ui: UIState { UIState.shared }
    static var store: Store { Store.shared }

    /// A new presentation of a type, started the way that type is made:
    /// a song from its lyrics, scripture from the Bible, the rest with the
    /// groups they usually have.
    static func presentation(_ kind: PresentationKind) {
        guard ui.allows(.editLibrary) else { return }
        switch kind {
        case .song: ui.showLyricPaste = true; return
        case .scripture: ui.showBible = true; return
        default: break
        }
        var p = Presentation(name: "New \(kind.title)", kind: kind)
        switch kind {
        case .message:
            p.groups = [SlideGroup(name: "Title", color: SlideGroup.defaultColor(for: "Title"), slides: [.text("Message title")]),
                        SlideGroup(name: "Points", color: SlideGroup.defaultColor(for: "Points"), slides: [.text("")])]
        case .announcement:
            var s = Slide.text(""); s.autoAdvance = 8
            p.groups = [SlideGroup(name: "Announcements", color: SlideGroup.defaultColor(for: "Announcements"), slides: [s])]
            p.loops = true
        default:
            p.groups = [SlideGroup(name: "Group", color: SlideGroup.defaultColor(for: ""), slides: [.text("")])]
        }
        store.update(p)
        if p.id != ui.presentationID { ui.editing = false }
        ui.presentationID = p.id; ui.itemIndex = nil
        ui.editing = true
    }

    static func playlist() {
        guard ui.allows(.editLibrary) else { return }
        let pl = Playlist(name: "Playlist \(store.show.playlists.count + 1)", date: Date())
        store.editShow { $0.playlists.append(pl) }
        ui.playlistID = pl.id; ui.itemIndex = nil
        ui.sidebar = .playlists
    }
}

/// A row picked in the Library: a playlist or a presentation.
enum LibraryPick: Hashable { case presentation(UUID), playlist(UUID) }

/// What the Library does to several picked rows at once.
@MainActor
enum LibraryPicks {
    static var store: Store { Store.shared }

    /// The picked playlists in Library order and presentations by name, not the order they were clicked.
    static func resolve(_ items: Set<LibraryPick>) -> (playlists: [Playlist], presentations: [Presentation]) {
        var pls: [Playlist] = [], ps: [Presentation] = []
        for i in items {
            switch i {
            case .playlist(let id): if let pl = store.playlist(id) { pls.append(pl) }
            case .presentation(let id): if let p = store.presentation(id) { ps.append(p) }
            }
        }
        let order = store.show.playlists.map(\.id)
        pls.sort { (order.firstIndex(of: $0.id) ?? 0) < (order.firstIndex(of: $1.id) ?? 0) }
        ps.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (pls, ps)
    }

    static func duplicate(_ pls: [Playlist]) {
        let copies = pls.map { pl in
            var c = pl; c.id = UUID(); c.name += " copy"; c.directorSetlistID = nil
            c.items = c.items.map { var i = $0; i.id = UUID(); return i }
            return c
        }
        store.editShow { $0.playlists += copies }
    }

    /// One new playlist holding the picked ones in order, each under a header
    /// with its name unless it starts with a header of its own. Returns its id.
    @discardableResult static func combine(_ pls: [Playlist]) -> UUID {
        var c = Playlist(name: LibraryBundle.unique("Combined", taken: Set(store.show.playlists.map { $0.name.lowercased() })), date: Date())
        for pl in pls {
            if pl.items.first?.isHeader != true { c.items.append(PlaylistItem(kind: .header(pl.name))) }
            c.items += pl.items.map { var i = $0; i.id = UUID(); return i }
        }
        store.editShow { $0.playlists.append(c) }
        return c.id
    }

    /// Playlists are removed (their songs stay); presentations go to the Trash and out of every playlist.
    static func delete(_ items: Set<LibraryPick>) {
        let ui = UIState.shared
        let (pls, ps) = resolve(items)
        let gone = Set(pls.map(\.id))
        if !gone.isEmpty {
            store.editShow { $0.playlists.removeAll { gone.contains($0.id) } }
            if let id = ui.playlistID, gone.contains(id) { ui.playlistID = nil; ui.itemIndex = nil }
        }
        for p in ps {
            if ui.presentationID == p.id { ui.presentationID = nil }
            store.delete(p.id)
        }
    }
}
