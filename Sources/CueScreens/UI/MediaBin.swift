import SwiftUI
import UniformTypeIdentifiers

/// The bottom dock is the media and audio browser. The service order has its own strip
/// above it (ServiceStrip). Media and Audio each have a sidebar of where things are (the bin,
/// live inputs, collections, folders on this Mac) beside what's there.
struct MediaBrowser: View {
    @Bindable var ui = UIState.shared
    var body: some View {
        switch ui.bottom {
        case .media: MediaPane()
        case .audio: AudioBin()
        case .macros: MacroDrawer()
        case .clock: ClockDrawer()
        }
    }
}

/// The Media and Audio switch at the left of each pane's top bar.
struct BrowserModeSwitch: View {
    @Bindable var ui = UIState.shared
    var body: some View {
        HStack(spacing: 2) {
            ForEach(UIState.Bottom.visible, id: \.self) { b in
                let on = ui.bottom == b
                Button { ui.bottom = b } label: {
                    Text(b.rawValue).font(Signal.sans(12, on ? .semibold : .regular))
                        .foregroundStyle(on ? Signal.ink : Signal.inkMuted)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(on ? Signal.surfaceRaised : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Browse \(b.rawValue.lowercased())")
            }
        }
    }
}

/// A row in a browser sidebar.
struct BrowserRow: View {
    var icon: String
    var title: String
    var selected: Bool
    var count: Int? = nil
    var indent: CGFloat = 0
    var live = false
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 11)).frame(width: 15)
                .foregroundStyle(selected ? Signal.accent : Signal.inkMuted)
            Text(title).font(Signal.sans(12, selected ? .semibold : .regular)).lineLimit(1)
                .foregroundStyle(selected ? Signal.ink : Signal.inkMuted)
            if live { Circle().fill(Signal.program).frame(width: 6, height: 6) }
            Spacer(minLength: 0)
            if let count { Text("\(count)").font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle) }
        }
        .padding(.leading, 8 + indent).padding(.trailing, 8).frame(height: 24)
        .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(selected ? Signal.accentSoft : .clear))
        .contentShape(Rectangle())
    }
}

/// A sidebar section caption, with an optional add button.
struct BrowserCaption: View {
    var title: String
    var action: (() -> Void)? = nil
    var actionHelp = ""
    var body: some View {
        HStack {
            Caps(title)
            Spacer()
            if let action {
                Button(action: action) { Image(systemName: "plus").font(.system(size: 10, weight: .bold)).foregroundStyle(Signal.inkSubtle) }
                    .buttonStyle(.plain).help(actionHelp)
            }
        }
        .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
    }
}

/// A linked folder and, opened, its subfolders, as rows.
struct FolderTreeRows: View {
    var path: String
    var title: String
    var depth: Int
    @Binding var selection: String?
    @Binding var expanded: Set<String>
    var onUnlink: (() -> Void)? = nil
    var library = MediaLibrary.shared

    var body: some View {
        let open = expanded.contains(path)
        let sub = open ? library.listing(path).folders : []
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 0) {
                Button {
                    if open { expanded.remove(path) } else { expanded.insert(path); library.refresh(path) }
                } label: {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.system(size: 8, weight: .bold))
                        .foregroundStyle(Signal.inkSubtle).frame(width: 12, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(open ? "Hide the folders inside" : "Show the folders inside")
                .padding(.leading, CGFloat(depth) * 12)
                BrowserRow(icon: open ? "folder.fill" : "folder", title: title, selected: selection == path)
                    .onTapGesture { selection = path; library.refresh(path) }
            }
            .contextMenu {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                Button("Reload") { library.refresh(path) }
                if let onUnlink { Divider(); Button("Remove from the sidebar", action: onUnlink) }
            }
            ForEach(sub, id: \.self) { p in
                FolderTreeRows(path: p, title: (p as NSString).lastPathComponent, depth: depth + 1, selection: $selection, expanded: $expanded)
            }
        }
    }
}

/// A one-line question in a small window; nil when cancelled or left blank.
@MainActor
func askForName(_ title: String, _ text: String, _ value: String) -> String? {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = text
    let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    f.stringValue = value
    a.accessoryView = f
    a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
    a.window.initialFirstResponder = f
    guard a.runModal() == .alertFirstButtonReturn else { return nil }
    let v = f.stringValue.trimmingCharacters(in: .whitespaces)
    return v.isEmpty ? nil : v
}

/// Media: where it is on the left, what's there on the right.
struct MediaPane: View {
    enum Source: Hashable { case bin, inputs, collection(UUID), folder(String) }
    enum Kind: String, CaseIterable { case all = "All", video = "Video", image = "Image" }

    var store = Store.shared
    var live = Live.shared
    var library = MediaLibrary.shared
    @AppStorage("mediaSource") private var sourceKey = "bin"
    @AppStorage("mediaTileWidth") private var tileWidth = 150.0
    @AppStorage("mediaList") private var asList = false
    @State private var kind: Kind = .all
    @State private var search = ""
    @State private var expanded: Set<String> = []
    @State private var targeted = false
    @State private var editing: UUID?
    @State private var pickingWindow = false
    @State private var viewOptions = false

    // The selection is kept as a string so it survives a relaunch: bin, inputs, c:<id>, f:<path>.
    private var source: Source {
        if sourceKey == "inputs" { return .inputs }
        if sourceKey.hasPrefix("c:"), let id = UUID(uuidString: String(sourceKey.dropFirst(2))), store.show.mediaCollections.contains(where: { $0.id == id }) { return .collection(id) }
        if sourceKey.hasPrefix("f:") { return .folder(String(sourceKey.dropFirst(2))) }
        return .bin
    }
    private func select(_ s: Source) {
        switch s {
        case .bin: sourceKey = "bin"
        case .inputs: sourceKey = "inputs"
        case .collection(let id): sourceKey = "c:" + id.uuidString
        case .folder(let p): sourceKey = "f:" + p
        }
    }
    private var folderSelection: Binding<String?> {
        Binding(get: { if case .folder(let p) = source { return p }; return nil },
                set: { if let p = $0 { select(.folder(p)) } })
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 210)
            Rectangle().fill(Signal.line).frame(width: 1)
            VStack(spacing: 0) {
                topBar
                Hairline()
                content
            }
            .background(targeted ? Signal.accentSoft.opacity(0.3) : .clear)
            .dropDestination(for: URL.self) { urls, _ in add(urls) } isTargeted: { targeted = $0 }
        }
        .sheet(item: Binding(get: { editing.map(EditID.init) }, set: { editing = $0?.id })) { e in
            if let i = store.show.media.firstIndex(where: { $0.id == e.id }) {
                MediaEditorSheet(media: Binding(get: { store.show.media.indices.contains(i) ? store.show.media[i] : MediaRef(path: "", kind: .image) },
                                                set: { v in store.editShow { if $0.media.indices.contains(i) { $0.media[i] = v } } }))
            }
        }
        .sheet(isPresented: $pickingWindow) {
            WindowPickerSheet { m in
                if !store.show.media.contains(where: { $0.path == m.path }) { store.editShow { $0.media.append(m) } }
            }
        }
        .onAppear {
            if case .folder(let p) = source {
                library.refresh(p)
                // Open the tree down to the folder that was showing.
                for f in store.show.mediaFolders where p.hasPrefix(f.path) {
                    var q = p
                    while q.count >= f.path.count { expanded.insert(q); q = (q as NSString).deletingLastPathComponent }
                }
            }
        }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                BrowserCaption(title: "Library")
                BrowserRow(icon: "photo.on.rectangle", title: "Media bin", selected: source == .bin,
                           count: store.show.media.filter { $0.kind != .audio }.count)
                    .onTapGesture { select(.bin) }
                BrowserRow(icon: "video", title: "Cameras and inputs", selected: source == .inputs)
                    .onTapGesture { select(.inputs) }
                BrowserCaption(title: "Collections", action: { newCollection() }, actionHelp: "New collection")
                ForEach(store.show.mediaCollections) { c in
                    BrowserRow(icon: "square.stack", title: c.name, selected: source == .collection(c.id), count: c.items.count)
                        .onTapGesture { select(.collection(c.id)) }
                        .dropDestination(for: URL.self) { urls, _ in addTo(c.id, urls) }
                        .contextMenu {
                            Button("Rename…") { rename(c.id) }
                            Button("Delete collection", role: .destructive) {
                                store.editShow { $0.mediaCollections.removeAll { $0.id == c.id } }
                                if source == .collection(c.id) { select(.bin) }
                            }
                        }
                }
                BrowserCaption(title: "Folders", action: linkFolder, actionHelp: "Show a folder here")
                if store.show.mediaFolders.isEmpty {
                    Text("Show a folder like Computer Graphics Media here").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).padding(.horizontal, 10)
                }
                ForEach(store.show.mediaFolders) { f in
                    FolderTreeRows(path: f.path, title: f.name, depth: 0, selection: folderSelection, expanded: $expanded, onUnlink: {
                        store.editShow { $0.mediaFolders.removeAll { $0.id == f.id } }
                    })
                }
            }
            .padding(.horizontal, 6).padding(.bottom, 10)
        }
        .background(Signal.surface)
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 10) {
            breadcrumb.layoutPriority(1)
            Spacer(minLength: 8)
            if let a = live.audio {
                Label(a.name, systemImage: "speaker.wave.2.fill").font(Signal.sans(11)).foregroundStyle(Signal.accent).lineLimit(1)
                    .frame(maxWidth: 160)
            }
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(Signal.inkSubtle)
                TextField("Search", text: $search).textFieldStyle(.plain).font(Signal.sans(12)).frame(minWidth: 70, maxWidth: 140)
            }
            .padding(.horizontal, 8).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised))
            Button { viewOptions.toggle() } label: {
                Image(systemName: "slider.horizontal.3").font(.system(size: 12))
                    .foregroundStyle(kind == .all ? Signal.inkMuted : Signal.accent)
            }
            .buttonStyle(.plain).help("Show videos or images, thumbnail size, list")
            .popover(isPresented: $viewOptions, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("Show", selection: $kind) { ForEach(Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
                        .pickerStyle(.segmented)
                    Picker("As", selection: $asList) { Text("Thumbnails").tag(false); Text("List").tag(true) }
                        .pickerStyle(.segmented)
                    if !asList {
                        HStack { Text("Size"); Slider(value: $tileWidth, in: 100...240) }
                    }
                }
                .font(Signal.sans(12)).padding(12).frame(width: 240)
            }
            Menu {
                Button("Add files…") { pick() }
                Button("App window…") { pickingWindow = true }
                Divider()
                Button("New collection") { newCollection() }
                Button("Show a folder here…") { linkFolder() }
            } label: { Image(systemName: "plus").font(.system(size: 12, weight: .semibold)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Add media files or an app window, make a collection, or show a folder here")
        }
        .padding(.horizontal, 12).frame(height: 36)
        .background(Signal.surfaceHeader)
    }

    @ViewBuilder private var breadcrumb: some View {
        switch source {
        case .bin: Text("Media bin").font(Signal.sans(12, .semibold))
        case .inputs: Text("Cameras and inputs").font(Signal.sans(12, .semibold))
        case .collection(let id): Text(store.show.mediaCollections.first { $0.id == id }?.name ?? "Collection").font(Signal.sans(12, .semibold))
        case .folder(let p):
            let root = store.show.mediaFolders.first { p.hasPrefix($0.path) }
            let parts = crumbs(p, root: root)
            HStack(spacing: 4) {
                ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                    if i > 0 { Image(systemName: "chevron.right").font(.system(size: 8, weight: .bold)).foregroundStyle(Signal.inkSubtle) }
                    Button(part.name) { select(.folder(part.path)); expanded.insert(part.path) }
                        .buttonStyle(.plain).font(Signal.sans(12, i == parts.count - 1 ? .semibold : .regular))
                        .foregroundStyle(i == parts.count - 1 ? Signal.ink : Signal.inkMuted).lineLimit(1)
                }
            }
        }
    }

    private func crumbs(_ p: String, root: MediaFolder?) -> [(name: String, path: String)] {
        guard let root else { return [((p as NSString).lastPathComponent, p)] }
        var out: [(name: String, path: String)] = [(root.name, root.path)]
        var acc = root.path
        for r in p.dropFirst(root.path.count).split(separator: "/") { acc += "/" + r; out.append((String(r), acc)) }
        return out
    }

    // MARK: What's here

    private var subfolders: [String] {
        guard case .folder(let p) = source else { return [] }
        let all = library.listing(p).folders
        return search.isEmpty ? all : all.filter { ($0 as NSString).lastPathComponent.localizedCaseInsensitiveContains(search) }
    }

    private var items: [MediaRef] {
        var list: [MediaRef]
        switch source {
        case .bin: list = store.show.media.filter { $0.kind != .audio }
        case .inputs: list = cameras
        case .collection(let id):
            let ids = store.show.mediaCollections.first { $0.id == id }?.items ?? []
            list = ids.compactMap { i in store.show.media.first { $0.id == i } }
        case .folder(let p): list = library.listing(p).files.filter { $0.kind != .audio }
        }
        switch kind {
        case .all: break
        case .video: list = list.filter { $0.kind == .video }
        case .image: list = list.filter { $0.kind == .image }
        }
        if !search.isEmpty { list = list.filter { $0.name.localizedCaseInsensitiveContains(search) } }
        return list
    }

    @ViewBuilder private var content: some View {
        let list = items, dirs = subfolders
        if list.isEmpty && dirs.isEmpty {
            Text(emptyText).font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if asList {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(dirs, id: \.self) { d in folderListRow(d); Hairline() }
                    ForEach(list) { m in listRow(m); Hairline() }
                }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: tileWidth, maximum: tileWidth + 40), spacing: 12)], alignment: .leading, spacing: 12) {
                    ForEach(dirs, id: \.self) { d in folderTile(d) }
                    ForEach(list) { m in tile(m) }
                }
                .padding(12)
            }
        }
    }

    private var emptyText: String {
        if !search.isEmpty { return "Nothing called \"\(search)\" here" }
        switch source {
        case .bin: return "Drop images and videos here, or show a folder from this Mac on the left"
        case .inputs: return "No cameras, capture cards or NDI sources found"
        case .collection: return "Drag media from the bin or a folder onto this collection"
        case .folder: return "No images or videos in this folder"
        }
    }

    private func isLive(_ m: MediaRef) -> Bool { live.media?.path == m.path || live.audio?.path == m.path }

    private func tile(_ m: MediaRef) -> some View {
        let h = tileWidth * 9 / 16
        return VStack(alignment: .leading, spacing: 4) {
            ZStack {
                Color.black
                if let img = picture(m) {
                    Image(nsImage: img).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: icon(m)).font(.system(size: 22)).foregroundStyle(Signal.inkSubtle)
                }
            }
            .frame(width: tileWidth, height: h).clipped()
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(isLive(m) ? Signal.program : Signal.line, lineWidth: isLive(m) ? 3 : 1).padding(-1))
            .overlay(alignment: .bottomTrailing) {
                if let d = library.duration(m) {
                    Text(MediaLibrary.time(d)).font(Signal.mono(10)).foregroundStyle(.white)
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(RoundedRectangle(cornerRadius: 3).fill(.black.opacity(0.6))).padding(4)
                }
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 3) {
                    if m.adjust != nil { Image(systemName: "slider.horizontal.3") }
                    if m.loop && m.kind == .video { Image(systemName: "repeat") }
                    if m.muted && m.kind == .video { Image(systemName: "speaker.slash") }
                }
                .font(.system(size: 9, weight: .bold)).foregroundStyle(.white).padding(5)
            }
            Text(m.name).font(Signal.sans(11)).lineLimit(1).frame(width: tileWidth, alignment: .leading)
                .foregroundStyle(isLive(m) ? Signal.ink : Signal.inkMuted)
        }
        .contentShape(Rectangle())
        .onTapGesture { live.perform(.playMedia(m)) }
        .slideCommand(SlideCommand(title: m.name, media: m))
        .contextMenu { menu(m) }
        .help(m.path)
    }

    private func folderTile(_ d: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 4).fill(Signal.surfaceRaised)
                Image(systemName: "folder.fill").font(.system(size: 28)).foregroundStyle(Signal.inkSubtle)
            }
            .frame(width: tileWidth, height: tileWidth * 9 / 16)
            Text((d as NSString).lastPathComponent).font(Signal.sans(11, .semibold)).lineLimit(1).frame(width: tileWidth, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture { open(d) }
        .help("Open \((d as NSString).lastPathComponent)")
    }

    private func open(_ d: String) {
        if case .folder(let p) = source { expanded.insert(p) }
        expanded.insert(d)
        select(.folder(d)); library.refresh(d)
    }

    private func folderListRow(_ d: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "folder.fill").foregroundStyle(Signal.inkSubtle).frame(width: 52)
            Text((d as NSString).lastPathComponent).font(Signal.sans(12, .semibold))
            Spacer()
        }
        .padding(.horizontal, 12).frame(height: 32)
        .contentShape(Rectangle())
        .onTapGesture { open(d) }
        .help("Open \((d as NSString).lastPathComponent)")
    }

    private func listRow(_ m: MediaRef) -> some View {
        HStack(spacing: 10) {
            ZStack {
                Color.black
                if let img = picture(m) { Image(nsImage: img).resizable().aspectRatio(contentMode: .fill) }
                else { Image(systemName: icon(m)).font(.system(size: 10)).foregroundStyle(Signal.inkSubtle) }
            }
            .frame(width: 52, height: 29).clipShape(RoundedRectangle(cornerRadius: 3))
            .overlay(RoundedRectangle(cornerRadius: 3).stroke(isLive(m) ? Signal.program : .clear, lineWidth: 2))
            Text(m.name).font(Signal.sans(12, isLive(m) ? .semibold : .regular)).lineLimit(1)
            Spacer(minLength: 8)
            Text(m.kind.rawValue.capitalized).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).frame(width: 60, alignment: .leading)
            Text(library.duration(m).map(MediaLibrary.time) ?? "").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle).frame(width: 56, alignment: .trailing)
            HStack(spacing: 4) {
                if m.loop && m.kind == .video { Image(systemName: "repeat") }
                if m.adjust != nil { Image(systemName: "slider.horizontal.3") }
            }
            .font(.system(size: 10)).foregroundStyle(Signal.inkSubtle).frame(width: 34, alignment: .trailing)
        }
        .padding(.horizontal, 12).frame(height: 36)
        .background(isLive(m) ? Signal.accentSoft.opacity(0.5) : .clear)
        .contentShape(Rectangle())
        .onTapGesture { live.perform(.playMedia(m)) }
        .slideCommand(SlideCommand(title: m.name, media: m))
        .contextMenu { menu(m) }
        .help("Click to play. Drag onto a slide to play it with that slide.")
    }

    private func picture(_ m: MediaRef) -> NSImage? {
        if m.adjust?.changesPicture == true, let img = AdjustedImages.shared.image(m, size: CGSize(width: 256, height: 144), scale: 1) { return img }
        return library.thumb(m)
    }

    private func icon(_ m: MediaRef) -> String {
        switch m.kind {
        case .audio: return "music.note"
        case .camera: return "video.fill"
        case .ndi: return "dot.radiowaves.left.and.right"
        case .window: return "macwindow"
        case .image: return "photo"
        default: return "film"
        }
    }

    // MARK: Item menu

    @ViewBuilder private func menu(_ m: MediaRef) -> some View {
        let inBin = store.show.media.contains { $0.id == m.id }
        if m.kind == .image || m.kind == .video {
            Button("Edit…") { editing = bin(m).id }
        }
        if m.kind == .video {
            Button(m.loop ? "Play once" : "Loop") { edit(bin(m)) { $0.loop.toggle() } }
            // A 2 s crossfade from the end back to the start, for footage not edited to loop.
            // Matched by the real file, so a path through a renamed or linked folder counts as the same clip.
            let key = SoftLoop.canonical(m.path)
            let on = store.show.softLoops.contains { SoftLoop.canonical($0) == key }
            Button(on ? "Soft Loop Off" : "Soft Loop (2 s Fade)") {
                store.editShow { s in
                    if on { s.softLoops.removeAll { SoftLoop.canonical($0) == key } } else { s.softLoops.append(m.path) }
                }
            }
            Button(m.muted ? "Unmute" : "Mute") { edit(bin(m)) { $0.muted.toggle() } }
        }
        Menu("Add to collection") {
            ForEach(store.show.mediaCollections) { c in
                Button(c.name) { addTo(c.id, [m]) }.disabled(c.items.contains(m.id))
            }
            if !store.show.mediaCollections.isEmpty { Divider() }
            Button("New collection…") { if let id = newCollection() { addTo(id, [m]) } }
        }
        if case .collection(let id) = source {
            Button("Remove from this collection") {
                store.editShow { s in if let i = s.mediaCollections.firstIndex(where: { $0.id == id }) { s.mediaCollections[i].items.removeAll { $0 == m.id } } }
            }
        }
        Button("Use as logo") { store.editShow { $0.logo = m } }
        if m.kind != .audio {
            Menu("Play on a screen") {
                ForEach(store.show.screens.filter { $0.role == .audience && $0.enabled }) { sc in
                    Button(sc.name) { playOnScreen(m, sc.id) }
                }
            }
            if !store.show.canvases.isEmpty {
                Menu("Play on a canvas") {
                    ForEach(store.show.canvases) { c in Button(c.name) { live.perform(.canvasMedia(canvas: c.id, media: m)) } }
                }
            }
        }
        if m.kind == .image || m.kind == .video || m.kind == .audio {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: m.path)]) }
        }
        if inBin {
            Divider()
            Button("Remove from the media bin", role: .destructive) {
                store.editShow { s in
                    s.media.removeAll { $0.id == m.id }
                    for i in s.mediaCollections.indices { s.mediaCollections[i].items.removeAll { $0 == m.id } }
                }
            }
        }
    }

    /// The bin's copy of a file, added if it isn't there yet (a folder's file being edited or collected).
    @discardableResult private func bin(_ m: MediaRef) -> MediaRef {
        if let b = store.show.media.first(where: { $0.id == m.id || $0.path == m.path }) { return b }
        store.editShow { $0.media.append(m) }
        return m
    }

    private func edit(_ m: MediaRef, _ body: (inout MediaRef) -> Void) {
        store.editShow { s in if let i = s.media.firstIndex(where: { $0.id == m.id }) { body(&s.media[i]) } }
    }

    // MARK: Adding

    private func addTo(_ id: UUID, _ refs: [MediaRef]) {
        let ids = refs.map { bin($0).id }
        store.editShow { s in
            if let i = s.mediaCollections.firstIndex(where: { $0.id == id }) {
                for x in ids where !s.mediaCollections[i].items.contains(x) { s.mediaCollections[i].items.append(x) }
            }
        }
    }

    @discardableResult private func addTo(_ id: UUID, _ urls: [URL]) -> Bool {
        let refs = urls.compactMap { MediaLibrary.ref($0.path) }
        addTo(id, refs)
        return !refs.isEmpty
    }

    @discardableResult private func add(_ urls: [URL]) -> Bool {
        // A folder dropped on the browser is shown in the sidebar, not copied.
        var linked = false
        for u in urls where (try? u.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            if !store.show.mediaFolders.contains(where: { $0.path == u.path }) { store.editShow { $0.mediaFolders.append(MediaFolder(path: u.path)) } }
            linked = true
        }
        let refs = urls.compactMap { MediaLibrary.ref($0.path) }
        if case .collection(let id) = source { addTo(id, refs) }
        else {
            let fresh = refs.filter { r in !store.show.media.contains { $0.path == r.path } }
            store.editShow { $0.media += fresh }
        }
        return linked || !refs.isEmpty
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .movie, .audio]
        if panel.runModal() == .OK { add(panel.urls) }
    }

    private func linkFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        panel.prompt = "Show in Churchfront Screens"
        panel.message = "Its pictures, videos and sounds show in the browser where they are. Nothing is copied."
        guard panel.runModal() == .OK else { return }
        for u in panel.urls where !store.show.mediaFolders.contains(where: { $0.path == u.path }) {
            store.editShow { $0.mediaFolders.append(MediaFolder(path: u.path)) }
        }
        if let u = panel.urls.first { select(.folder(u.path)); expanded.insert(u.path) }
    }

    @discardableResult private func newCollection() -> UUID? {
        guard let name = askForName("New collection", "Name it for a series, a service or a kind of media.", "Collection \(store.show.mediaCollections.count + 1)") else { return nil }
        let c = ItemCollection(name: name)
        store.editShow { $0.mediaCollections.append(c) }
        select(.collection(c.id))
        return c.id
    }

    private func rename(_ id: UUID) {
        guard let c = store.show.mediaCollections.first(where: { $0.id == id }),
              let name = askForName("Rename collection", "", c.name) else { return }
        store.editShow { s in if let i = s.mediaCollections.firstIndex(where: { $0.id == id }) { s.mediaCollections[i].name = name } }
    }

    /// A screen's own media: the screen's canvas plays it (a canvas just for this screen is made the first time).
    private func playOnScreen(_ m: MediaRef, _ screenID: UUID) {
        var canvasID = store.show.screens.first { $0.id == screenID }?.canvasID
        if canvasID == nil {
            let name = store.show.screens.first { $0.id == screenID }?.name ?? "Screen"
            let c = MediaCanvas(name: name, width: 1920, height: 1080)
            store.editShow { s in
                s.canvases.append(c)
                if let i = s.screens.firstIndex(where: { $0.id == screenID }) { s.screens[i].canvasID = c.id; s.screens[i].canvasPart = nil }
            }
            canvasID = c.id
        }
        if let canvasID { live.perform(.canvasMedia(canvas: canvasID, media: m)) }
    }

    private struct EditID: Identifiable { var id: UUID }

    private var cameras: [MediaRef] { CameraFeed.devices().map(CameraFeed.ref(for:)) + NDIFeed.shared.sources().map(NDIFeed.ref(for:)) }
}
