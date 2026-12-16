import Foundation

/// ProPresenter 7's playlists, read straight from a workspace's
/// Playlists/Library file, so ProPresenter needn't be open with its
/// network API on (`ProPresenterLive` reads them that way). The file is only
/// read, never changed.
///
/// Its layout, as found in ProPresenter 7.x: the root's field 3 is the
/// library folder; a folder's field 12 holds its children (repeated field 1);
/// a playlist's field 13 holds its items (repeated field 1). An item has its
/// name in field 2 and is a header (field 3, color in 3.1 as four floats), a
/// presentation (field 4: 4.1.1 the file URL, 4.1.4.2 the path relative to
/// the workspace), or a placeholder (field 8).
enum ProPresenterPlaylists {
    enum Item {
        case header(String, RGBA?)
        case presentation(name: String, url: URL?, relative: String?)
        case placeholder(String)
    }

    struct Entry { var name: String; var items: [Item] }

    static func read(workspace: URL) -> [Entry] {
        guard let data = try? Data(contentsOf: workspace.appendingPathComponent("Playlists/Library")) else { return [] }
        let root = PBMessage(data)
        var out: [Entry] = []
        func walk(_ node: PBMessage) {
            if let items = node.message(13) {
                out.append(Entry(name: node.string(2) ?? "Playlist", items: items.messages(1).compactMap(item)))
            }
            for child in node.message(12)?.messages(1) ?? [] { walk(child) }
        }
        if let library = root.message(3) { walk(library) }
        return out
    }

    private static func item(_ m: PBMessage) -> Item? {
        let name = m.string(2) ?? ""
        if let h = m.message(3) {
            let c = h.message(1)
            let color = c.map { RGBA(r: $0.double(1) ?? 1, g: $0.double(2) ?? 1, b: $0.double(3) ?? 1, a: $0.double(4) ?? 1) }
            return .header(name, color)
        }
        if let p = m.message(4) {
            let ref = p.message(1)
            let url = ref?.string(1).flatMap(URL.init(string:))
            return .presentation(name: name, url: url, relative: ref?.message(4)?.string(2))
        }
        if m.has(8) { return .placeholder(name) }
        return nil
    }

    /// The workspace ProPresenter has open (its own setting), else the
    /// one named ProPresenter, as on a fresh install.
    static var activeWorkspace: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let s = CFPreferencesCopyAppValue("applicationShowDirectory" as CFString, "com.renewedvision.propresenter" as CFString) as? String {
            let u = URL(fileURLWithPath: (s as NSString).expandingTildeInPath)
            if FileManager.default.fileExists(atPath: u.appendingPathComponent("Libraries").path) { return u }
        }
        return home.appendingPathComponent("Library/Application Support/RenewedVision/ProPresenter/UserWorkspaces/ProPresenter")
    }

    static func isWorkspace(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("Libraries").path)
            && fm.fileExists(atPath: url.appendingPathComponent("Playlists/Library").path)
    }

    /// Brings a workspace's playlists in. Each presentation is found by its
    /// file: imported from the workspace when the library doesn't have it, or
    /// the library's copy of the same name. A playlist already here by name is
    /// left alone. Headers keep their colors; placeholders come over as placeholders.
    @MainActor
    static func importPlaylists(workspace: URL) async -> [String] {
        let store = Store.shared
        var lines: [String] = []
        for entry in read(workspace: workspace) {
            guard !store.show.playlists.contains(where: { $0.name.caseInsensitiveCompare(entry.name) == .orderedSame }) else {
                lines.append("Playlist \(entry.name): already here, left alone"); continue
            }
            var pl = Playlist(name: entry.name)
            var missing: [String] = []
            for item in entry.items {
                switch item {
                case .header(let name, let color):
                    var h = PlaylistItem(kind: .header(name))
                    h.color = color
                    pl.items.append(h)
                case .presentation(let name, let url, let relative):
                    guard let p = await presentation(name: name, url: url, relative: relative, workspace: workspace) else {
                        missing.append(name); continue
                    }
                    pl.items.append(PlaylistItem(kind: .presentation(p.id)))
                case .placeholder(let name):
                    pl.items.append(PlaylistItem(kind: .placeholder(name)))
                }
            }
            store.editShow { $0.playlists.append(pl) }
            let count = pl.items.filter { if case .presentation = $0.kind { return true } else { return false } }.count
            let holders = pl.items.filter { if case .placeholder = $0.kind { return true } else { return false } }.count
            var line = "Playlist \(entry.name): \(count) presentations, \(pl.items.count - count - holders) headers, \(holders) placeholders"
            if !missing.isEmpty { line += "; not found: \(missing.joined(separator: ", "))" }
            lines.append(line)
        }
        return lines
    }

    @MainActor
    private static func presentation(name: String, url: URL?, relative: String?, workspace: URL) async -> Presentation? {
        let store = Store.shared
        let fm = FileManager.default
        // The file in this workspace first (its relative path), then where the URL says.
        let files = [relative.map { workspace.appendingPathComponent($0) }, url].compactMap { $0 }.filter { fm.fileExists(atPath: $0.path) }
        let title = files.first.map { ProPresenterImport.cleanTitle($0.deletingPathExtension().lastPathComponent) } ?? name
        if let p = store.presentations.first(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame }) { return p }
        if let f = files.first {
            _ = await Importer.run([f])
            if let p = store.presentations.first(where: { $0.name.caseInsensitiveCompare(title) == .orderedSame }) { return p }
        }
        return store.presentations.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
    }
}
