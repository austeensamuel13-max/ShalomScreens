import Foundation

/// Gathers the media a library uses into its own Media folder: every
/// image, video and sound a presentation or the show points to outside that
/// folder is copied in, every reference is moved to the copy, and each file is
/// added to the media bin. Afterwards the library no longer depends on where
/// the files came from (ProPresenter's workspace, a Downloads folder). The
/// originals are only read, never moved or deleted.
@MainActor
enum MediaCollect {
    struct Report { var copied: [String] = []; var missing: [String] = []; var addedToBin = 0; var presentations = 0 }

    static func run(addToBin: Bool = true) -> Report {
        let store = Store.shared
        let fm = FileManager.default
        let dir = store.mediaDir.standardizedFileURL
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        var r = Report()
        var moved: [String: String] = [:]          // old path -> new path

        func newPath(_ old: String) -> String? {
            if let done = moved[old] { return done }
            let src = URL(fileURLWithPath: old).standardizedFileURL
            guard !src.path.hasPrefix(dir.path + "/") else { return nil }      // already in the library
            guard fm.fileExists(atPath: src.path) else {
                if !r.missing.contains(old) { r.missing.append(old) }
                return nil
            }
            // Same name already here: the same file is reused, a different one gets a number.
            var dest = dir.appendingPathComponent(src.lastPathComponent)
            var n = 2
            while fm.fileExists(atPath: dest.path), !fm.contentsEqual(atPath: dest.path, andPath: src.path) {
                dest = dir.appendingPathComponent("\(src.deletingPathExtension().lastPathComponent) \(n).\(src.pathExtension)")
                n += 1
            }
            if !fm.fileExists(atPath: dest.path) {
                do { try fm.copyItem(at: src, to: dest) } catch { r.missing.append(old); return nil }
                r.copied.append(dest.lastPathComponent)
            }
            moved[old] = dest.path
            return dest.path
        }

        /// Every MediaRef anywhere in a value, found in its JSON: an object with
        /// a path and a kind. Colours ("#...") and live inputs are left alone.
        func rewrite<T: Codable>(_ value: T) -> T? {
            let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            guard let data = try? enc.encode(value), let obj = try? JSONSerialization.jsonObject(with: data) else { return nil }
            var changed = false
            func walk(_ o: Any) -> Any {
                if var d = o as? [String: Any] {
                    if let p = d["path"] as? String, let k = d["kind"] as? String, ["image", "video", "audio"].contains(k),
                       let np = newPath(p) {
                        d["path"] = np; changed = true
                    }
                    for (k, v) in d where k != "path" { d[k] = walk(v) }
                    return d
                }
                if let a = o as? [Any] { return a.map(walk) }
                return o
            }
            let out = walk(obj)
            guard changed, let back = try? JSONSerialization.data(withJSONObject: out) else { return nil }
            return try? dec.decode(T.self, from: back)
        }

        for p in store.presentations {
            if let q = rewrite(p) { store.update(q); r.presentations += 1 }
        }
        if let s = rewrite(store.show) { store.editShow { $0 = s } }

        if addToBin {
            for path in Set(moved.values).sorted() where !store.show.media.contains(where: { $0.path == path }) {
                if let m = MediaRef.from(url: URL(fileURLWithPath: path)) {
                    store.editShow { $0.media.append(m) }
                    r.addedToBin += 1
                }
            }
        }
        return r
    }
}
