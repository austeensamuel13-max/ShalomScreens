import Foundation
import AppKit

/// Media is linked, never copied into the library (it would bloat it). So a file that moves
/// or is deleted breaks its slide. This finds media files that are missing, and ones kept in
/// temporary places (Downloads, Desktop), and points the library at a file's new place.
@MainActor
enum MediaCheck {
    struct Item: Identifiable, Hashable {
        var id: String { path }
        var path: String
        var usedBy: [String]          // presentation names, or "Media bin", "Show settings"
    }

    private static var cache: [String: (Bool, Date)] = [:]

    /// Whether a media path is a file that should be on disk (not a color, camera, NDI or window).
    static func isFile(_ m: MediaRef?) -> Bool {
        guard let m else { return false }
        return [.image, .video, .audio].contains(m.kind) && m.path.hasPrefix("/")
    }

    /// Whether the file is there, checked at most every few seconds per path.
    static func exists(_ path: String) -> Bool {
        if let (ok, at) = cache[path], Date().timeIntervalSince(at) < 5 { return ok }
        let ok = FileManager.default.fileExists(atPath: path)
        cache[path] = (ok, Date())
        return ok
    }

    static func isMissing(_ m: MediaRef?) -> Bool { isFile(m) && !exists(m!.path) }

    static let temporaryFolders: [String] = {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [home + "/Downloads/", home + "/Desktop/", "/private/tmp/", "/tmp/"]
    }()
    static func isTemporary(_ path: String) -> Bool { temporaryFolders.contains { path.hasPrefix($0) } }

    /// Every media file the library uses, with what uses it.
    static func allFiles() -> [String: [String]] {
        var uses: [String: [String]] = [:]
        func walk(_ v: Any, _ owner: String) {
            if let d = v as? [String: Any] {
                if let p = d["path"] as? String, p.hasPrefix("/"), let k = d["kind"] as? String, ["image", "video", "audio"].contains(k) {
                    if !(uses[p]?.contains(owner) ?? false) { uses[p, default: []].append(owner) }
                }
                for (_, x) in d { walk(x, owner) }
            } else if let a = v as? [Any] {
                for x in a { walk(x, owner) }
            }
        }
        let store = Store.shared
        for p in store.presentations { if let o = try? ObjectTools.dict(p) { walk(o, p.name) } }
        if let show = try? ObjectTools.dict(store.show) as? [String: Any] {
            for (k, v) in show { walk(v, k == "media" ? "Media bin" : "Show settings") }
        }
        return uses
    }

    static func missing() -> [Item] {
        cache = [:]
        return allFiles().filter { !exists($0.key) }.map { Item(path: $0.key, usedBy: $0.value) }.sorted { $0.path < $1.path }
    }

    static func temporary() -> [Item] {
        allFiles().filter { isTemporary($0.key) && exists($0.key) }.map { Item(path: $0.key, usedBy: $0.value) }.sorted { $0.path < $1.path }
    }

    /// Points everything that uses `old` at `new` (slides, themes, props, the media bin...), as edits.
    static func relink(_ old: String, to new: String) {
        let store = Store.shared
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let o = try? enc.encode(old), let n = try? enc.encode(new),
              let oldLit = String(data: o, encoding: .utf8), let newLit = String(data: n, encoding: .utf8) else { return }
        func swapped<T: Codable>(_ v: T) -> T? {
            guard let d = try? enc.encode(v), let text = String(data: d, encoding: .utf8), text.contains(oldLit) else { return nil }
            return try? dec.decode(T.self, from: Data(text.replacingOccurrences(of: oldLit, with: newLit).utf8))
        }
        for p in store.presentations { if let q = swapped(p) { store.update(q) } }
        if let s = swapped(store.show) { store.editShow { $0 = s } }
        cache[old] = nil; cache[new] = nil
        Live.shared.log("Media: \((old as NSString).lastPathComponent) now from \((new as NSString).deletingLastPathComponent)")
    }

    /// Moves a file into `folder` (a number added if the name is taken) and relinks it.
    @discardableResult
    static func move(_ path: String, into folder: URL) throws -> String {
        let fm = FileManager.default
        let src = URL(fileURLWithPath: path)
        let base = src.deletingPathExtension().lastPathComponent, ext = src.pathExtension
        var dest = folder.appendingPathComponent(src.lastPathComponent)
        var n = 2
        while fm.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent("\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)")); n += 1
        }
        try fm.moveItem(at: src, to: dest)
        relink(path, to: dest.path)
        return dest.path
    }

    /// The folder media is moved into by default: the first media folder set up in the browser.
    static var mainFolder: URL? {
        Store.shared.show.mediaFolders.first.map { URL(fileURLWithPath: $0.path) }
    }
}
