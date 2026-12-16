import SwiftUI
import UniformTypeIdentifiers

/// The audio side of the media and audio browser: where the sound is on the left
/// (music playlists, sounds in the bin, folders on this Mac), what's there on the right, and the
/// deck's transport, output, volume and meter across the top.
struct AudioBin: View {
    enum Source: Hashable { case playlist(UUID), sounds, folder(String) }

    var store = Store.shared
    var deck = AudioDeck.shared
    var library = MediaLibrary.shared
    @AppStorage("audioSource") private var sourceKey = ""
    @State private var expanded: Set<String> = []
    @State private var targeted = false
    @State private var search = ""

    // Kept as a string so it survives a relaunch: p:<id>, sounds, f:<path>. Empty is the first playlist.
    private var source: Source {
        if sourceKey == "sounds" { return .sounds }
        if sourceKey.hasPrefix("f:") { return .folder(String(sourceKey.dropFirst(2))) }
        if sourceKey.hasPrefix("p:"), let id = UUID(uuidString: String(sourceKey.dropFirst(2))), store.show.audioPlaylists.contains(where: { $0.id == id }) { return .playlist(id) }
        if let id = deck.playlistID ?? store.show.audioPlaylists.first?.id { return .playlist(id) }
        return .sounds
    }
    private func select(_ s: Source) {
        switch s {
        case .playlist(let id): sourceKey = "p:" + id.uuidString
        case .sounds: sourceKey = "sounds"
        case .folder(let p): sourceKey = "f:" + p
        }
    }
    private var folderSelection: Binding<String?> {
        Binding(get: { if case .folder(let p) = source { return p }; return nil },
                set: { if let p = $0 { select(.folder(p)) } })
    }
    private var current: AudioPlaylist? {
        if case .playlist(let id) = source { return store.show.audioPlaylists.first { $0.id == id } }
        return nil
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 210)
            Rectangle().fill(Signal.line).frame(width: 1)
            VStack(spacing: 0) {
                topBar
                Hairline()
                transport.padding(.horizontal, 12).padding(.vertical, 6)
                Hairline()
                content
            }
            .background(targeted ? Signal.accentSoft.opacity(0.3) : .clear)
            .dropDestination(for: URL.self) { urls, _ in add(urls) } isTargeted: { targeted = $0 }
        }
        .onAppear { if case .folder(let p) = source { library.refresh(p) } }
    }

    // MARK: Sidebar

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                BrowserCaption(title: "Music playlists", action: newPlaylist, actionHelp: "New music playlist")
                ForEach(store.show.audioPlaylists) { pl in
                    BrowserRow(icon: "music.note.list", title: pl.name, selected: source == .playlist(pl.id),
                               count: pl.tracks.count, live: deck.playlistID == pl.id)
                        .onTapGesture { select(.playlist(pl.id)) }
                        .onTapGesture(count: 2) { Live.shared.perform(.playAudioPlaylist(pl.id)) }
                        .slideCommand(SlideCommand(title: "Play \(pl.name)", actions: [.playAudioPlaylist(pl.id)]))
                        .help("Double-click to play this playlist. Drag onto a slide to play it with that slide.")
                        .dropDestination(for: URL.self) { urls, _ in addTracks(pl.id, urls.compactMap { MediaLibrary.ref($0.path) }) }
                        .contextMenu {
                            Button("Play") { Live.shared.perform(.playAudioPlaylist(pl.id)) }
                            Button("Rename…") {
                                if let n = askForName("Rename playlist", "", pl.name) { edit(pl.id) { $0.name = n } }
                            }
                            Divider()
                            Button("Delete playlist", role: .destructive) { store.editShow { $0.audioPlaylists.removeAll { $0.id == pl.id } } }
                        }
                }
                BrowserCaption(title: "Sounds")
                BrowserRow(icon: "speaker.wave.2", title: "Sounds in the bin", selected: source == .sounds,
                           count: store.show.media.filter { $0.kind == .audio }.count)
                    .onTapGesture { select(.sounds) }
                BrowserCaption(title: "Folders", action: linkFolder, actionHelp: "Show a folder here")
                if store.show.mediaFolders.isEmpty {
                    Text("Show a music folder from this Mac here").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).padding(.horizontal, 10)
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

    // MARK: Top bar and transport

    private var topBar: some View {
        HStack(spacing: 10) {
            Text(title).font(Signal.sans(12, .semibold)).lineLimit(1)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").font(.system(size: 10)).foregroundStyle(Signal.inkSubtle)
                TextField("Search", text: $search).textFieldStyle(.plain).font(Signal.sans(12)).frame(width: 120)
            }
            .padding(.horizontal, 8).frame(height: 24)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceRaised))
            outputMenu
        }
        .padding(.horizontal, 12).frame(height: 36)
        .background(Signal.surfaceHeader)
    }

    private var title: String {
        switch source {
        case .playlist(let id): return store.show.audioPlaylists.first { $0.id == id }?.name ?? "Music"
        case .sounds: return "Sounds in the bin"
        case .folder(let p): return (p as NSString).lastPathComponent
        }
    }

    private var transport: some View {
        HStack(spacing: 10) {
            if let m = deck.playing {
                Image(systemName: "music.note").foregroundStyle(Signal.program)
                Text(m.name).font(Signal.sans(12, .semibold)).lineLimit(1)
                Text(time(deck.position) + " / " + time(deck.duration)).font(Signal.mono(11)).foregroundStyle(Signal.inkMuted)
                PillButton(title: "Next", height: 22) { Live.shared.perform(.nextTrack) }.disabled(deck.playlistID == nil)
                    .help("Skip to the next track in the music playlist")
                PillButton(title: "Fade out", height: 22) { Live.shared.perform(.stopAudio) }
                    .help("Fade the music out and stop it")
                    .slideCommand(SlideCommand(title: "Stop music", actions: [.stopAudio]))
            } else {
                Text("No music playing").font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
            }
            if let p = deck.problem { Text(p).font(Signal.sans(11)).foregroundStyle(Signal.warning).lineLimit(2) }
            Spacer()
            Image(systemName: "speaker.wave.2").font(.system(size: 11)).foregroundStyle(Signal.inkMuted)
            Slider(value: Binding(get: { Double(deck.volume) }, set: { deck.volume = Float($0) }), in: 0...1).frame(width: 110).controlSize(.mini)
                .help("Music volume")
            LevelMeter(levels: deck.levels).frame(width: 140, height: 14)
        }
        .frame(height: 26)
    }

    // MARK: Output

    /// Where the sound goes: the Mac's default output or a chosen device (Dante Virtual Soundcard).
    private var outputMenu: some View {
        let out = AudioOutput.shared
        let chosen = out.resolvedUID
        let label: String = {
            if out.missing { return "\(out.chosenName) not connected" }
            if let u = chosen, let d = out.devices.first(where: { $0.uid == u }) { return d.name }
            return "Mac default (\(out.defaultName))"
        }()
        return Menu {
            Button { out.choose(nil) } label: {
                let t = "Mac default (\(out.defaultName))"
                if out.chosenUID.isEmpty && out.chosenName.isEmpty { Label(t, systemImage: "checkmark") } else { Text(t) }
            }
            Divider()
            ForEach(out.devices) { d in
                Button { out.choose(d) } label: {
                    let t = d.channels == 2 ? d.name : "\(d.name) (\(d.channels) channels)"
                    if d.uid == chosen { Label(t, systemImage: "checkmark") } else { Text(t) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: out.missing ? "exclamationmark.triangle.fill" : "hifispeaker")
                    .font(.system(size: 10))
                Text(label).font(Signal.sans(11, .semibold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundStyle(out.missing ? Signal.warning : Signal.inkMuted)
            .padding(.horizontal, 8).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 4).fill(Signal.surfaceRaised))
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden)
        .fixedSize()
        .help(out.missing
              ? "\(out.chosenName) isn't connected, so the sound is playing through the Mac's default output. It moves back when the device returns."
              : "Where Churchfront Screens sends its sound: music, slide audio and video sound. Dante Virtual Soundcard's channels 1 and 2 are left and right.")
    }

    // MARK: What's here

    @ViewBuilder private var content: some View {
        switch source {
        case .playlist:
            if let pl = current { playlistView(pl) } else { emptyView("Make a playlist for walk-in and post-service music. Drop music files here.") }
        case .sounds:
            let list = filtered(store.show.media.filter { $0.kind == .audio })
            if list.isEmpty { emptyView("Sound effects and single tracks you add sit here. Drop audio files here.") }
            else { trackList(list, playlistID: nil) }
        case .folder(let p):
            let l = library.listing(p)
            let dirs = l.folders, list = filtered(l.files.filter { $0.kind == .audio })
            if dirs.isEmpty && list.isEmpty { emptyView("No music or sounds in this folder") }
            else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(dirs, id: \.self) { d in
                            HStack(spacing: 10) {
                                Image(systemName: "folder.fill").foregroundStyle(Signal.inkSubtle).frame(width: 24)
                                Text((d as NSString).lastPathComponent).font(Signal.sans(12, .semibold))
                                Spacer()
                            }
                            .padding(.horizontal, 12).frame(height: 30)
                            .contentShape(Rectangle())
                            .onTapGesture { expanded.insert(p); expanded.insert(d); select(.folder(d)); library.refresh(d) }
                            Hairline()
                        }
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, t in trackRow(t, number: i + 1, playlistID: nil); Hairline() }
                    }
                }
            }
        }
    }

    private func filtered(_ list: [MediaRef]) -> [MediaRef] {
        search.isEmpty ? list : list.filter { $0.name.localizedCaseInsensitiveContains(search) }
    }

    private func emptyView(_ text: String) -> some View {
        Text(text).font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func playlistView(_ pl: AudioPlaylist) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Toggle("Shuffle", isOn: Binding(get: { pl.shuffle }, set: { v in edit(pl.id) { $0.shuffle = v } })).toggleStyle(.checkbox)
                    .help("Play the tracks in a random order")
                Toggle("Loop", isOn: Binding(get: { pl.loop }, set: { v in edit(pl.id) { $0.loop = v } })).toggleStyle(.checkbox)
                    .help("Start the playlist again after the last track")
                Text("Crossfade").foregroundStyle(Signal.inkMuted)
                Stepper("\(Int(pl.crossfade)) s", value: Binding(get: { pl.crossfade }, set: { v in edit(pl.id) { $0.crossfade = v } }), in: 0...12)
                    .help("Seconds each track fades into the next")
                Text("\(pl.tracks.count) tracks" + total(pl.tracks)).foregroundStyle(Signal.inkSubtle)
                Spacer()
                Button("Add music…") { pick(pl.id) }.buttonStyle(.link)
                PillButton(title: deck.playlistID == pl.id ? "Playing" : "Play", active: deck.playlistID == pl.id, height: 22) {
                    Live.shared.perform(.playAudioPlaylist(pl.id))
                }
                .disabled(pl.tracks.isEmpty)
                .help(deck.playlistID == pl.id ? "Playing now. Click to start it over." : "Play this playlist now")
            }
            .font(Signal.sans(11))
            .padding(.horizontal, 12).frame(height: 32)
            Hairline()
            if pl.tracks.isEmpty { emptyView("Drop music files here, drag them from a folder on the left, or Add music") }
            else { trackList(filtered(pl.tracks), playlistID: pl.id) }
        }
    }

    private func total(_ tracks: [MediaRef]) -> String {
        let ds = tracks.compactMap { library.duration($0) }
        guard ds.count == tracks.count, !ds.isEmpty else { return "" }
        return ", " + MediaLibrary.time(ds.reduce(0, +))
    }

    private func trackList(_ list: [MediaRef], playlistID: UUID?) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(list.enumerated()), id: \.offset) { i, t in
                    trackRow(t, number: i + 1, playlistID: playlistID)
                    Hairline()
                }
            }
        }
    }

    private func trackRow(_ t: MediaRef, number: Int, playlistID: UUID?) -> some View {
        let isOn = deck.playing?.path == t.path
        return HStack(spacing: 10) {
            ZStack {
                if isOn { Image(systemName: "speaker.wave.2.fill").font(.system(size: 10)).foregroundStyle(Signal.program) }
                else { Text("\(number)").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle) }
            }
            .frame(width: 24)
            Button { Live.shared.perform(.playMedia(t)) } label: {
                Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(Signal.inkMuted)
            }
            .buttonStyle(.plain).help("Play this track now")
            Text(t.name.replacingOccurrences(of: "." + (t.path as NSString).pathExtension, with: ""))
                .font(Signal.sans(12, isOn ? .semibold : .regular)).lineLimit(1)
                .foregroundStyle(isOn ? Signal.ink : Signal.inkMuted)
            Spacer(minLength: 8)
            Text(library.duration(t).map(MediaLibrary.time) ?? "").font(Signal.mono(11)).foregroundStyle(Signal.inkSubtle).frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, 12).frame(height: 30)
        .background(isOn ? Signal.accentSoft.opacity(0.5) : .clear)
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { Live.shared.perform(.playMedia(t)) }
        .slideCommand(SlideCommand(title: t.name, media: t))
        .help("Double-click to play this track now")
        .contextMenu {
            Button("Play now") { Live.shared.perform(.playMedia(t)) }
            Menu("Add to playlist") {
                ForEach(store.show.audioPlaylists.filter { $0.id != playlistID }) { pl in Button(pl.name) { addTracks(pl.id, [t]) } }
                Divider()
                Button("New playlist…") { if let id = newPlaylistID() { addTracks(id, [t]) } }
            }
            if playlistID == nil && !store.show.media.contains(where: { $0.path == t.path }) {
                Button("Add to sounds") { store.editShow { $0.media.append(t) } }
            }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: t.path)]) }
            if let pid = playlistID {
                Divider()
                Button("Move up") { move(pid, t, by: -1) }
                Button("Move down") { move(pid, t, by: 1) }
                Button("Remove from playlist", role: .destructive) { edit(pid) { $0.tracks.removeAll { $0.id == t.id } } }
            } else if case .sounds = source {
                Divider()
                Button("Remove from the bin", role: .destructive) { store.editShow { $0.media.removeAll { $0.id == t.id } } }
            }
        }
    }

    private func move(_ pid: UUID, _ t: MediaRef, by d: Int) {
        edit(pid) { pl in
            guard let i = pl.tracks.firstIndex(where: { $0.id == t.id }) else { return }
            let j = i + d
            guard pl.tracks.indices.contains(j) else { return }
            pl.tracks.swapAt(i, j)
        }
    }

    // MARK: Changing

    private func edit(_ id: UUID, _ body: (inout AudioPlaylist) -> Void) {
        store.editShow { s in if let i = s.audioPlaylists.firstIndex(where: { $0.id == id }) { body(&s.audioPlaylists[i]) } }
    }

    private func addTracks(_ id: UUID, _ refs: [MediaRef]) -> Bool {
        let audio = refs.filter { $0.kind == .audio }.map { r -> MediaRef in var t = r; t.id = UUID(); t.loop = false; return t }
        guard !audio.isEmpty else { return false }
        edit(id) { $0.tracks += audio }
        return true
    }

    @discardableResult private func add(_ urls: [URL]) -> Bool {
        let refs = urls.compactMap { MediaLibrary.ref($0.path) }.filter { $0.kind == .audio }
        guard !refs.isEmpty else { return false }
        if case .playlist(let id) = source { return addTracks(id, refs) }
        let fresh = refs.filter { r in !store.show.media.contains { $0.path == r.path } }
        store.editShow { $0.media += fresh }
        select(.sounds)
        return true
    }

    private func newPlaylist() { _ = newPlaylistID() }

    private func newPlaylistID() -> UUID? {
        guard let name = askForName("New music playlist", "Walk-in, offering, post-service: music that plays on its own.", "Music \(store.show.audioPlaylists.count + 1)") else { return nil }
        let pl = AudioPlaylist(name: name)
        store.editShow { $0.audioPlaylists.append(pl) }
        select(.playlist(pl.id))
        return pl.id
    }

    private func linkFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = true
        panel.prompt = "Show in Churchfront Screens"
        panel.message = "Its music and sounds show in the browser where they are. Nothing is copied."
        guard panel.runModal() == .OK else { return }
        for u in panel.urls where !store.show.mediaFolders.contains(where: { $0.path == u.path }) {
            store.editShow { $0.mediaFolders.append(MediaFolder(path: u.path)) }
        }
        if let u = panel.urls.first { select(.folder(u.path)); expanded.insert(u.path) }
    }

    private func pick(_ id: UUID) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.audio]
        if panel.runModal() == .OK { _ = addTracks(id, panel.urls.compactMap { MediaLibrary.ref($0.path) }) }
    }

    private func time(_ t: Double) -> String { let s = max(0, Int(t)); return String(format: "%d:%02d", s / 60, s % 60) }
}

/// A Signal meter: two rows of segments from -60 to 0 dB, teal to amber to
/// red, with the 12 degree slant of the Churchfront mark.
struct LevelMeter: View {
    var levels: (Float, Float)
    private let segments = 24

    var body: some View {
        VStack(spacing: 2) {
            row(levels.0)
            row(levels.1)
        }
        .accessibilityLabel("Audio level \(Int(max(levels.0, levels.1))) dB")
    }

    private func row(_ db: Float) -> some View {
        GeometryReader { g in
            let lit = Int(((Double(db) + 60) / 60 * Double(segments)).rounded(.down))
            HStack(spacing: 1.5) {
                ForEach(0..<segments, id: \.self) { i in
                    let level = -60 + Double(i) / Double(segments) * 60
                    let color = level > -6 ? Signal.danger : (level > -18 ? Signal.warning : Signal.success)
                    Parallelogram()
                        .fill(i < lit ? color : Signal.surfaceSunken)
                        .frame(width: (g.size.width - 1.5 * Double(segments - 1)) / Double(segments))
                }
            }
        }
    }
}

private struct Parallelogram: Shape {
    func path(in r: CGRect) -> Path {
        let slant = r.height * 0.21            // the 12 degree cut
        var p = Path()
        p.move(to: CGPoint(x: r.minX + slant, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - slant, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
        p.closeSubpath()
        return p
    }
}
