import Foundation

/// Keynote `.key` files, without Keynote installed. A .key is a zip (or an
/// older package folder) of IWA files: Snappy-compressed protobuf archives.
/// Each slide is Index/Slide-<id>.iwa; the slide order is the order the ids
/// are listed in Index/Document.iwa. Text lives in TSWP.StorageArchive
/// records (type 2001): field 1 is the kind (0 body, 3 text box, 4 note),
/// field 3 the text. Notes become the slide's stage notes.
enum KeynoteImport {
    static func presentation(from url: URL) throws -> Presentation {
        let files = try entries(url)
        guard let docData = files["Index/Document.iwa"], let doc = PagesReader.decodeIWA(docData) else {
            throw ImportError.unreadable(url.lastPathComponent)
        }
        // Slides in order: by where each slide's id is first referenced in the document.
        let docBytes = [UInt8](doc)
        let slides: [(id: Int, data: Data)] = files.compactMap { name, data in
            guard name.hasPrefix("Index/Slide"), name.hasSuffix(".iwa"), !name.contains("Template") else { return nil }
            let stem = (name as NSString).lastPathComponent.dropFirst("Slide".count).dropLast(".iwa".count)
            let id = Int(stem.drop(while: { $0 == "-" })) ?? Int.max
            return (id, data)
        }
        let ordered = slides.sorted { firstReference($0.id, in: docBytes) < firstReference($1.id, in: docBytes) }

        var group = SlideGroup(name: "Slides", color: SlideGroup.defaultColor(for: "Title"))
        for (_, data) in ordered {
            guard let decoded = PagesReader.decodeIWA(data) else { continue }
            let stories = storages(decoded)
            let shown = stories.filter { $0.kind != 4 }.map(\.text).filter { !isPlaceholder($0) }
            let notes = stories.filter { $0.kind == 4 }.map(\.text).joined(separator: "\n")
            var s = Slide.text(shown.joined(separator: "\n\n"))
            s.label = shown.first.map { String($0.split(separator: "\n").first ?? "").prefix(40).description } ?? ""
            s.notes = notes
            group.slides.append(s)
        }
        guard !group.slides.isEmpty else { throw ImportError.unreadable(url.lastPathComponent) }
        var p = Presentation(name: url.deletingPathExtension().lastPathComponent, kind: .message, groups: [group])
        p.themeID = nil   // follows its type's theme
        return p
    }

    // MARK: Container

    /// Every Index/*.iwa member, from a zip or a package folder.
    static func entries(_ url: URL) throws -> [String: Data] {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        var out: [String: Data] = [:]
        if isDir.boolValue {
            let index = url.appendingPathComponent("Index")
            if let names = try? FileManager.default.contentsOfDirectory(atPath: index.path) {
                for n in names where n.hasSuffix(".iwa") { out["Index/\(n)"] = try? Data(contentsOf: index.appendingPathComponent(n)) }
            }
            if out.isEmpty, FileManager.default.fileExists(atPath: url.appendingPathComponent("Index.zip").path) {
                return try entries(url.appendingPathComponent("Index.zip"))
            }
            return out
        }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("cuescreens-key-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-q", "-o", url.path, "Index/*", "-d", tmp.path]
        p.standardOutput = Pipe(); p.standardError = Pipe()
        try p.run(); p.waitUntilExit()
        let index = tmp.appendingPathComponent("Index")
        for n in (try? FileManager.default.contentsOfDirectory(atPath: index.path)) ?? [] where n.hasSuffix(".iwa") {
            out["Index/\(n)"] = try? Data(contentsOf: index.appendingPathComponent(n))
        }
        if out.isEmpty { throw ImportError.unreadable(url.lastPathComponent) }
        return out
    }

    static func firstReference(_ id: Int, in b: [UInt8]) -> Int {
        guard id != Int.max else { return Int.max }
        var pat: [UInt8] = [0x08]
        var v = id
        repeat { var byte = UInt8(v & 0x7F); v >>= 7; if v > 0 { byte |= 0x80 }; pat.append(byte) } while v > 0
        guard b.count >= pat.count else { return Int.max }
        for i in 0...(b.count - pat.count) where b[i] == 0x08 && b[i..<(i + pat.count)].elementsEqual(pat) { return i }
        return Int.max
    }

    // MARK: Archives

    struct Storage { var kind: Int; var text: String }

    /// Walks an IWA stream: [varint length][ArchiveInfo][payloads...]. ArchiveInfo
    /// field 2 lists MessageInfo {1 type, 3 length} for the payloads that follow.
    static func storages(_ d: Data) -> [Storage] {
        let b = [UInt8](d)
        var i = 0
        var out: [Storage] = []
        func varint() -> Int? {
            var r = 0, shift = 0
            while i < b.count {
                let c = b[i]; i += 1
                r |= Int(c & 0x7F) << shift
                if c < 0x80 { return r }
                shift += 7
                if shift > 56 { return nil }
            }
            return nil
        }
        while i < b.count {
            guard let infoLen = varint(), i + infoLen <= b.count else { break }
            let info = PBMessage(bytes: Array(b[i..<(i + infoLen)]))
            i += infoLen
            for mi in info.messages(2) {
                let type = mi.int(1) ?? 0, len = mi.int(3) ?? 0
                guard i + len <= b.count else { return out }
                if type == 2001 {
                    let m = PBMessage(bytes: Array(b[i..<(i + len)]))
                    let text = m.all(3).compactMap { v -> String? in
                        if case .bytes(let bytes) = v { return String(bytes: bytes, encoding: .utf8) }
                        return nil
                    }.joined()
                    let clean = text.replacingOccurrences(of: "\u{2029}", with: "\n").replacingOccurrences(of: "\u{2028}", with: "\n")
                        .replacingOccurrences(of: "\u{FFFC}", with: "")
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !clean.isEmpty { out.append(Storage(kind: m.int(1) ?? 0, text: clean)) }
                }
                i += len
            }
        }
        return out
    }

    /// Keynote's own empty-placeholder prompts.
    static func isPlaceholder(_ s: String) -> Bool {
        ["Slide Title", "Slide Subtitle", "Slide Body", "Title", "Body", "Double-tap to edit"].contains(s)
    }
}
