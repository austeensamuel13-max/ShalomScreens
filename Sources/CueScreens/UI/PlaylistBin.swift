import SwiftUI

/// The playlists bin, a pane under the service header, shown or
/// hidden with its button (or Option Command 0). Playlists can sit in folders (`ShowConfig.playlistFolders`,
/// each an ordered list of playlist ids); the rest follow `ShowConfig.playlists`' order. Drag to reorder
/// within a folder or among the loose ones; right-click to move one into a folder, rename, duplicate or delete.
struct PlaylistBin: View {
    var current: UUID?
    var pick: (UUID) -> Void
    var addHeader: () -> Void
    var addPlaceholder: () -> Void
    var delete: (Playlist) -> Void
    var store = Store.shared
    var ui = UIState.shared
    @AppStorage("playlistFoldersClosed") private var closedRaw = ""
    @AppStorage("playlistBinHeight") private var height = 220.0
    @State private var renaming: UUID?
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var closed: Set<String> { Set(closedRaw.split(separator: ",").map(String.init)) }
    private func toggle(_ f: ItemCollection) {
        var c = closed
        if c.contains(f.id.uuidString) { c.remove(f.id.uuidString) } else { c.insert(f.id.uuidString) }
        closedRaw = c.sorted().joined(separator: ",")
    }

    private var folders: [ItemCollection] { store.show.playlistFolders }
    private var filed: Set<UUID> { Set(folders.flatMap(\.items)) }
    private var loose: [Playlist] { store.show.playlists.filter { !filed.contains($0.id) } }
    private func playlists(in f: ItemCollection) -> [Playlist] { f.items.compactMap { id in store.show.playlists.first { $0.id == id } } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Caps("Playlists")
                Spacer()
                Button { newFolder() } label: { Image(systemName: "folder.badge.plus").font(.system(size: 11)) }
                    .buttonStyle(.plain).foregroundStyle(Signal.inkMuted).help("New folder")
                Menu {
                    Button("New playlist") { NewItems.playlist() }
                    Button("New folder") { newFolder() }
                    Divider()
                    Button("Add header to this playlist", action: addHeader)
                    Button("Add placeholder to this playlist", action: addPlaceholder)
                } label: { Image(systemName: "plus").font(.system(size: 11, weight: .semibold)) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).foregroundStyle(Signal.inkMuted).fixedSize()
                    .help("New playlist or folder, or add to this playlist")
            }
            .padding(.horizontal, 12).padding(.top, 6).padding(.bottom, 2)
            // Native selection, not tap handlers: in a reorderable list a tap can be taken for a drag.
            List(selection: Binding<UUID?>(get: { current }, set: { id in
                guard let id else { return }
                if let f = folders.first(where: { $0.id == id }) { withAnimation(.easeOut(duration: 0.12)) { toggle(f) } }
                else { pick(id) }
            })) {
                ForEach(folders) { f in
                    folderRow(f).tag(f.id)
                    if !closed.contains(f.id.uuidString) {
                        ForEach(playlists(in: f)) { row($0, indent: 18).tag($0.id) }
                            .onMove { from, to in moveIn(f.id, from, to) }
                    }
                }
                ForEach(loose) { row($0, indent: 0).tag($0.id) }
                    .onMove { from, to in moveLoose(from, to) }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 24)
            .frame(height: CGFloat(height))
            ResizeHandle(value: $height, range: 90...600, reset: 220, growsDown: true)
        }
        .background(Signal.surfaceRaised.opacity(0.25))
    }

    // MARK: Rows

    private func folderRow(_ f: ItemCollection) -> some View {
        let open = !closed.contains(f.id.uuidString)
        return HStack(spacing: 6) {
            Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                .foregroundStyle(Signal.inkSubtle).frame(width: 10)
            Image(systemName: open ? "folder" : "folder.fill").font(.system(size: 11)).foregroundStyle(Signal.inkMuted)
            nameField(f.id, f.name) { n in editFolder(f.id) { $0.name = n } }
            Spacer(minLength: 4)
            if !open { Text("\(f.items.count)").font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle) }
        }
        .contextMenu {
            Button("Rename") { startRename(f.id, f.name) }
            Button("New playlist in this folder") {
                NewItems.playlist()
                if let id = ui.playlistID { file(id, in: f.id) }
            }
            Divider()
            Button("Delete folder (keeps its playlists)", role: .destructive) {
                store.editShow { $0.playlistFolders.removeAll { $0.id == f.id } }
            }
        }
    }

    private func row(_ pl: Playlist, indent: CGFloat) -> some View {
        let on = pl.id == current
        let isLive = Live.shared.slide?.playlistID == pl.id
        return HStack(spacing: 7) {
            Image(systemName: pl.date != nil ? "calendar" : "list.bullet")
                .font(.system(size: 11)).foregroundStyle(on ? Signal.accent : Signal.inkSubtle).frame(width: 14)
            nameField(pl.id, pl.date.map(ServiceHeader.dateText) ?? pl.name) { n in rename(pl.id, n) }
                .foregroundStyle(on ? Signal.accent : Signal.ink)
            if pl.date != nil, pl.name != longDate(pl.date!) {
                Text(pl.name).font(Signal.sans(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
            }
            Spacer(minLength: 4)
            if isLive { Circle().fill(Signal.program).frame(width: 6, height: 6).help("On air") }
        }
        .padding(.leading, indent)
        .padding(.vertical, 1)
        .contextMenu {
            Button("Open") { pick(pl.id) }
            Button("Rename") { startRename(pl.id, pl.name) }
            Button("Duplicate") { LibraryPicks.duplicate([pl]) }
            Menu("Move to folder") {
                ForEach(folders) { f in
                    Button((f.items.contains(pl.id) ? "✓ " : "") + f.name) { file(pl.id, in: f.id) }
                }
                if !folders.isEmpty { Divider() }
                Button("New folder…") { let id = newFolder(); file(pl.id, in: id) }
                if filed.contains(pl.id) { Button("Out of its folder") { file(pl.id, in: nil) } }
            }
            Divider()
            Button("Delete playlist…", role: .destructive) { delete(pl) }
        }
    }

    /// The name, or a text field while it's being renamed.
    @ViewBuilder private func nameField(_ id: UUID, _ name: String, commit: @escaping (String) -> Void) -> some View {
        if renaming == id {
            TextField("Name", text: $draft).textFieldStyle(.plain).font(Signal.sans(12)).focused($focused)
                .onSubmit { finish(commit) }
                .onChange(of: focused) { _, f in if !f { finish(commit) } }
                .onAppear { focused = true }
        } else {
            Text(name).font(Signal.sans(12)).lineLimit(1)
        }
    }

    private func longDate(_ d: Date) -> String { let f = DateFormatter(); f.dateStyle = .long; return f.string(from: d) }

    // MARK: Changes

    private func startRename(_ id: UUID, _ name: String) { draft = name; renaming = id }
    private func finish(_ commit: (String) -> Void) {
        let n = draft.trimmingCharacters(in: .whitespaces)
        if !n.isEmpty { commit(n) }
        renaming = nil
    }

    private func rename(_ id: UUID, _ name: String) {
        store.editShow { s in if let i = s.playlists.firstIndex(where: { $0.id == id }) { s.playlists[i].name = name } }
    }

    private func editFolder(_ id: UUID, _ body: (inout ItemCollection) -> Void) {
        store.editShow { s in if let i = s.playlistFolders.firstIndex(where: { $0.id == id }) { body(&s.playlistFolders[i]) } }
    }

    @discardableResult private func newFolder() -> UUID {
        let f = ItemCollection(name: "New folder")
        store.editShow { $0.playlistFolders.append(f) }
        startRename(f.id, f.name)
        return f.id
    }

    /// Into a folder (at its end), or out of every folder with nil.
    private func file(_ pl: UUID, in folder: UUID?) {
        store.editShow { s in
            for i in s.playlistFolders.indices { s.playlistFolders[i].items.removeAll { $0 == pl } }
            if let folder, let i = s.playlistFolders.firstIndex(where: { $0.id == folder }) { s.playlistFolders[i].items.append(pl) }
        }
    }

    private func moveIn(_ folder: UUID, _ from: IndexSet, _ to: Int) {
        store.editShow { s in
            guard let i = s.playlistFolders.firstIndex(where: { $0.id == folder }) else { return }
            // Only ids that still name a playlist count as rows.
            var rows = s.playlistFolders[i].items.filter { id in s.playlists.contains { $0.id == id } }
            rows.move(fromOffsets: from, toOffset: to)
            s.playlistFolders[i].items = rows
        }
    }

    private func moveLoose(_ from: IndexSet, _ to: Int) {
        store.editShow { s in
            let inFolders = Set(s.playlistFolders.flatMap(\.items))
            var free = s.playlists.filter { !inFolders.contains($0.id) }
            free.move(fromOffsets: from, toOffset: to)
            s.playlists = s.playlists.filter { inFolders.contains($0.id) } + free
        }
    }
}
