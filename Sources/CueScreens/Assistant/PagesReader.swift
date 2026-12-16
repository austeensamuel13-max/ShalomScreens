import Foundation

/// Reads the words out of a Pages document without Pages installed, so it
/// can be handed to Claude or ChatGPT (neither accepts .pages files).
///
/// A .pages file is a zip (or, from older versions, a folder) holding
/// Index/Document.iwa: chunks of Snappy-compressed protobuf. The document's
/// text lives in it as plain UTF-8 runs; the body is the longest run, and
/// other long runs (text boxes, notes) come with it in document order.
/// If the file carries a QuickLook PDF preview, that is offered too.
enum PagesReader {
    struct Result {
        var text: String?
        var previewPDF: Data?
    }

    static func read(_ url: URL) -> Result {
        let iwa = documentIWA(url)
        let text = iwa.flatMap(decodeIWA).flatMap(textRuns)
        return Result(text: text, previewPDF: previewPDF(url))
    }

    // MARK: Container

    private static func documentIWA(_ url: URL) -> Data? {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue {
            let direct = url.appendingPathComponent("Index/Document.iwa")
            if let d = try? Data(contentsOf: direct) { return d }
            let zip = url.appendingPathComponent("Index.zip")
            return unzip(zip, member: "Index/Document.iwa")
        }
        return unzip(url, member: "Index/Document.iwa")
    }

    private static func previewPDF(_ url: URL) -> Data? {
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue { return try? Data(contentsOf: url.appendingPathComponent("QuickLook/Preview.pdf")) }
        return unzip(url, member: "QuickLook/Preview.pdf")
    }

    private static func unzip(_ zip: URL, member: String) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        p.arguments = ["-p", zip.path, member]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 && !data.isEmpty ? data : nil
    }

    // MARK: IWA and Snappy

    /// IWA chunks: one byte 0x00, a 3 byte little-endian length, then raw Snappy.
    static func decodeIWA(_ d: Data) -> Data? {
        let b = [UInt8](d)
        var i = 0
        var out = Data()
        while i + 4 <= b.count {
            guard b[i] == 0 else { return out.isEmpty ? nil : out }
            let n = Int(b[i + 1]) | Int(b[i + 2]) << 8 | Int(b[i + 3]) << 16
            i += 4
            guard i + n <= b.count, let chunk = snappy(Array(b[i..<(i + n)])) else { return out.isEmpty ? nil : out }
            out.append(contentsOf: chunk)
            i += n
        }
        return out
    }

    /// Raw Snappy decompression.
    static func snappy(_ s: [UInt8]) -> [UInt8]? {
        var i = 0
        var length = 0, shift = 0
        while i < s.count {
            let c = s[i]; i += 1
            length |= Int(c & 0x7F) << shift
            if c < 0x80 { break }
            shift += 7
            if shift > 35 { return nil }
        }
        var out = [UInt8]()
        out.reserveCapacity(min(length, s.count * 255))   // a decompressed block can't be larger than this; a bogus length can't take the memory
        while i < s.count {
            let tag = s[i]; i += 1
            switch tag & 3 {
            case 0:   // literal
                var len = Int(tag >> 2)
                if len >= 60 {
                    let extra = len - 59
                    guard i + extra <= s.count else { return nil }
                    len = 0
                    for k in 0..<extra { len |= Int(s[i + k]) << (8 * k) }
                    i += extra
                }
                len += 1
                guard i + len <= s.count else { return nil }
                out.append(contentsOf: s[i..<(i + len)])
                i += len
            case 1:   // copy, 1 byte offset
                guard i < s.count else { return nil }
                let len = Int((tag >> 2) & 7) + 4
                let off = Int(tag >> 5) << 8 | Int(s[i]); i += 1
                guard copy(&out, off, len) else { return nil }
            case 2:   // copy, 2 byte offset
                guard i + 2 <= s.count else { return nil }
                let len = Int(tag >> 2) + 1
                let off = Int(s[i]) | Int(s[i + 1]) << 8; i += 2
                guard copy(&out, off, len) else { return nil }
            default:  // copy, 4 byte offset
                guard i + 4 <= s.count else { return nil }
                let len = Int(tag >> 2) + 1
                let off = Int(s[i]) | Int(s[i + 1]) << 8 | Int(s[i + 2]) << 16 | Int(s[i + 3]) << 24; i += 4
                guard copy(&out, off, len) else { return nil }
            }
        }
        return out.count == length ? out : nil
    }

    private static func copy(_ out: inout [UInt8], _ off: Int, _ len: Int) -> Bool {
        guard off > 0, off <= out.count else { return false }
        let start = out.count - off
        for k in 0..<len { out.append(out[start + k]) }   // may overlap itself
        return true
    }

    // MARK: Text

    /// The longest readable UTF-8 run is the body; other runs of 120 or more
    /// characters (text boxes, footnotes) follow in document order.
    static func textRuns(_ d: Data) -> String? {
        let b = [UInt8](d)
        var runs: [(start: Int, text: String)] = []
        var i = 0
        while i < b.count {
            var j = i
            while j < b.count {
                let c = b[j]
                if c == 0x09 || c == 0x0A || c == 0x0D || (c >= 0x20 && c < 0x7F) { j += 1; continue }
                // A whole multibyte character counts as text.
                let need = c >= 0xF0 && c < 0xF8 ? 3 : c >= 0xE0 ? 2 : c >= 0xC2 && c < 0xE0 ? 1 : -1
                guard need > 0, j + need < b.count, (1...need).allSatisfy({ b[j + $0] & 0xC0 == 0x80 }) else { break }
                j += need + 1
            }
            if j - i >= 40, let s = String(bytes: b[i..<j], encoding: .utf8), s.contains(" ") {
                runs.append((i, s))
            }
            i = max(j, i + 1)
        }
        guard let body = runs.max(by: { $0.text.count < $1.text.count }), body.text.count >= 40 else { return nil }
        let keep = runs.filter { $0.text.count >= 120 || $0.start == body.start }
        let joined = keep.sorted { $0.start < $1.start }.map(\.text).joined(separator: "\n\n")
        // Pages separates paragraphs with U+2029 and lines with U+2028.
        var text = joined.replacingOccurrences(of: "\u{2029}", with: "\n").replacingOccurrences(of: "\u{2028}", with: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // A stray protobuf byte can lead the first run.
        while let f = text.unicodeScalars.first, !CharacterSet.alphanumerics.union(.punctuationCharacters).contains(f) || "#$%&*".unicodeScalars.contains(f) {
            text.unicodeScalars.removeFirst()
        }
        return text
    }
}
