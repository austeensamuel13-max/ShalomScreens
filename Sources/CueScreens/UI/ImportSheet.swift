import SwiftUI
import UniformTypeIdentifiers

/// Brings songs and sermons in from ProPresenter, text, ChordPro and OpenLyrics,
/// pictures as slides (images, a folder or zip of them, a PDF), and
/// playlists exported from CueScreens.
enum Importer {
    struct Result {
        var added: [String] = []; var skipped: [String] = []; var failed: [String] = []
        var playlists: [String] = []
        var addedIDs: [UUID] = []
        var notes: [String] = []         // from playlist files: what to check before the service
    }

    /// Imports files and folders. A presentation whose name is already in the
    /// library is skipped, so importing twice never duplicates; a deck of
    /// pictures is numbered instead, since its name is only a guess.
    @MainActor
    static func run(_ urls: [URL]) async -> Result {
        let media = Store.shared.mediaDir
        let bundles = urls.filter { $0.pathExtension.lowercased() == LibraryBundle.fileExtension }
        let rest = urls.filter { $0.pathExtension.lowercased() != LibraryBundle.fileExtension }
        let found: [(URL, Swift.Result<Presentation, Error>, Bool)] = await Task.detached {
            var out: [(URL, Swift.Result<Presentation, Error>, Bool)] = []
            var loose: [URL] = []
            for url in rest {
                var isDir: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
                let ext = url.pathExtension.lowercased()
                if isDir.boolValue && ext != "key" {
                    let pictures = ImageImport.images(in: url)
                    if !pictures.isEmpty && !ImageImport.hasPresentations(url) {
                        out.append((url, Swift.Result { try ImageImport.presentation(named: url.lastPathComponent, images: pictures, media: media) }, true))
                    } else {
                        out += ProPresenterImport.library(at: url).map { ($0.0, $0.1, false) }
                    }
                } else if ImageImport.isImage(url) {
                    loose.append(url)
                } else if ext == "pdf" {
                    out.append((url, Swift.Result { try ImageImport.pdf(url, media: media) }, true))
                } else if ext == "zip" {
                    out.append((url, Swift.Result {
                        let tmp = try ImageImport.unzip(url)
                        defer { try? FileManager.default.removeItem(at: tmp) }
                        let pictures = ImageImport.images(in: tmp)
                        guard !pictures.isEmpty else { throw ImportError.unsupported(url.lastPathComponent) }
                        return try ImageImport.presentation(named: url.deletingPathExtension().lastPathComponent, images: pictures, media: media)
                    }, true))
                } else {
                    out.append((url, Swift.Result { try TextImport.any(url: url) }, false))
                }
            }
            // Pictures dropped together are one deck.
            if !loose.isEmpty {
                let pictures = ImageImport.ordered(loose)
                out.append((pictures[0], Swift.Result { try ImageImport.presentation(named: ImageImport.name(for: pictures), images: pictures, media: media) }, true))
            }
            return out
        }.value

        var r = Result()
        let store = Store.shared
        var names = Set(store.presentations.map { $0.name.lowercased() })
        for (url, res, pictures) in found {
            switch res {
            case .success(var p):
                if names.contains(p.name.lowercased()) {
                    guard pictures else { r.skipped.append(p.name); continue }
                    p.name = LibraryBundle.unique(p.name, taken: names)
                }
                p.id = UUID()
                p.themeID = nil   // imports follow their type's theme
                store.update(p)
                names.insert(p.name.lowercased())
                r.added.append(p.name)
                r.addedIDs.append(p.id)
            case .failure(let e):
                r.failed.append("\(url.lastPathComponent): \(e.localizedDescription)")
            }
        }
        for url in bundles {
            do {
                let b = try LibraryBundle.importFile(url)
                r.playlists += b.playlists
                r.added += b.added
                r.skipped += b.reused
                r.failed += b.missing.map { "\(url.lastPathComponent): \($0) was missing" }
                r.notes += b.notes
            } catch {
                r.failed.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        return r
    }

    /// One line for the operator: what came in.
    static func summary(_ r: Result) -> String {
        var parts: [String] = []
        if !r.playlists.isEmpty { parts.append("Added \(r.playlists.count == 1 ? "the playlist \(r.playlists[0])" : "\(r.playlists.count) playlists").") }
        parts.append("Added \(r.added.count). Skipped \(r.skipped.count) already in the library. \(r.failed.count) could not be read.")
        if !r.notes.isEmpty { parts.append("Check \(r.notes.count == 1 ? "one thing" : "\(r.notes.count) things") before the service.") }
        return parts.joined(separator: " ")
    }

    /// The libraries of the workspace ProPresenter has open; it was
    /// always the one named ProPresenter in older versions.
    static var proPresenterLibraries: URL { ProPresenterPlaylists.activeWorkspace.appendingPathComponent("Libraries") }
}

struct ImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var working = false
    @State private var result: Importer.Result?
    @State private var liveReport: String?
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Import").font(Brand.font(18, .bold))
            Text("ProPresenter 7 and 6 files and libraries, Keynote, plain text or SongSelect lyrics, ChordPro and OpenLyrics, or search PraiseCharts. Pictures become slides: drop a batch of images, a folder or zip of them (a Canva download), or a PDF, and they come in as one presentation in name order. Playlists exported from Churchfront Screens come in with their songs and media. Songs already in your library are skipped.")
                .font(Brand.font(12)).foregroundStyle(Brand.dim)
            HStack {
                Button("Choose files") { pick(folders: false) }
                Button("Import a ProPresenter library") { pick(folders: true) }
                Button("Bring over ProPresenter's playlists, timers and messages") {
                    working = true
                    Task { @MainActor in
                        do { liveReport = try await ProPresenterLive.run().lines.joined(separator: "\n") }
                        catch { liveReport = error.localizedDescription }
                        working = false
                    }
                }
                .help("Reads the ProPresenter open on this Mac through its network API. Nothing in ProPresenter changes.")
            }
            .disabled(working)
            PraiseChartsSearch()
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(targeted ? Brand.refresh : Brand.line, style: StrokeStyle(lineWidth: 2, dash: [6]))
                .overlay(Text(working ? "Importing" : "Or drop files and folders here").font(Brand.font(13)).foregroundStyle(Brand.dim))
                .frame(height: 110)
                .dropDestination(for: URL.self) { urls, _ in go(urls); return true } isTargeted: { targeted = $0 }
            if let r = result {
                VStack(alignment: .leading, spacing: 4) {
                    Text(Importer.summary(r))
                        .font(Brand.font(13, .semibold))
                    ScrollView {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(r.failed, id: \.self) { Text($0).font(Brand.font(11)).foregroundStyle(Brand.dim) }
                            ForEach(r.notes, id: \.self) { Text($0).font(Brand.font(11)).foregroundStyle(Brand.grey) }
                            ForEach(r.added, id: \.self) { Text($0).font(Brand.font(11)) }
                        }
                    }.frame(maxHeight: 180)
                }
            }
            if let liveReport {
                Text(liveReport).font(Brand.font(12)).textSelection(.enabled)
            }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20).frame(width: 520)
    }

    private func pick(folders: Bool) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = folders
        panel.canChooseFiles = !folders
        if folders, FileManager.default.fileExists(atPath: Importer.proPresenterLibraries.path) {
            panel.directoryURL = Importer.proPresenterLibraries
        }
        if panel.runModal() == .OK { go(panel.urls) }
    }

    private func go(_ urls: [URL]) {
        working = true
        Task { @MainActor in
            result = await Importer.run(urls)
            working = false
        }
    }
}

/// PraiseCharts in the Import sheet: search, then import a song from its
/// lyrics, with chords when the church owns the chart.
struct PraiseChartsSearch: View {
    @State private var query = ""
    @State private var songs: [PraiseCharts.Song] = []
    @State private var status = ""
    @State private var busy: Int? = nil
    @State private var searching = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("PraiseCharts").font(Brand.font(13, .semibold))
            if !PraiseCharts.signedIn {
                Text("Sign in to PraiseCharts in Settings, General to search it here.").font(Brand.font(11)).foregroundStyle(Brand.dim)
            } else {
                HStack {
                    TextField("Song title and artist", text: $query).onSubmit(search)
                    Button("Search", action: search).disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || searching)
                }
                if !songs.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(songs) { s in
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(s.title).font(Brand.font(12, .semibold))
                                        Text([s.artist, s.key.map { "key \($0)" }, s.bpm.isEmpty ? nil : "\(s.bpm) bpm",
                                              s.ownsChords ? "chords in your library" : "lyrics only"]
                                                .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                            .font(Brand.font(11)).foregroundStyle(Brand.dim)
                                    }
                                    Spacer()
                                    Button(busy == s.id ? "Importing" : "Import") { importSong(s) }.disabled(busy != nil)
                                }
                            }
                        }
                    }.frame(maxHeight: 160)
                }
                if !status.isEmpty { Text(status).font(Brand.font(11)).foregroundStyle(Brand.dim).textSelection(.enabled) }
            }
        }
    }

    private func search() {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        searching = true; status = "Searching"
        Task { @MainActor in
            do { songs = try await PraiseCharts.search(q); status = songs.isEmpty ? "Nothing on PraiseCharts for \(q)." : "" }
            catch { status = error.localizedDescription }
            searching = false
        }
    }

    private func importSong(_ s: PraiseCharts.Song) {
        busy = s.id
        Task { @MainActor in
            do {
                let r = try await PraiseCharts.importSong(s)
                status = "\(r.presentation.name): " + r.notes.joined(separator: ", ") + "."
            } catch { status = error.localizedDescription }
            busy = nil
        }
    }
}
