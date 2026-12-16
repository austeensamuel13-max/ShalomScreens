import AppKit
import Foundation

/// RTF from ProPresenter (and anything else) to plain text and a TextStyle.
enum RTF {
    /// AppKit's reading of the RTF, or nil when the RTF does not look whole.
    /// AppKit's reader can spin forever on a damaged file (seen in its
    /// expanded color table), so only well formed RTF goes to it, without
    /// that table (it only repeats the color table's colors with a color space).
    static func attributed(_ data: Data) -> NSAttributedString? {
        guard let safe = sanitized(data) else { return nil }
        return try? NSAttributedString(data: safe, options: [.documentType: NSAttributedString.DocumentType.rtf],
                                       documentAttributes: nil)
    }

    /// Balanced braces, starts with `{\rtf`, ends at the closing brace, and
    /// the `{\*\expandedcolortbl ...}` group removed.
    static func sanitized(_ data: Data) -> Data? {
        let b = [UInt8](data)
        guard b.count >= 7, b.starts(with: Array("{\\rtf".utf8)) else { return nil }
        let open = UInt8(ascii: "{"), close = UInt8(ascii: "}"), slash = UInt8(ascii: "\\")
        var depth = 0
        var i = 0
        var end = -1
        while i < b.count {
            let c = b[i]
            if c == slash { i += 2; continue }
            if c == 0 { return nil }
            if c == open { depth += 1 }
            if c == close {
                depth -= 1
                if depth == 0 { end = i; break }
                if depth < 0 { return nil }
            }
            i += 1
        }
        guard end > 0 else { return nil }
        var out = Array(b[...end])
        let marker = Array("{\\*\\expandedcolortbl".utf8)
        if let start = firstIndex(of: marker, in: out) {
            var d = 0, j = start
            while j < out.count {
                if out[j] == slash { j += 2; continue }
                if out[j] == open { d += 1 }
                if out[j] == close { d -= 1; if d == 0 { break } }
                j += 1
            }
            guard j < out.count else { return nil }
            out.removeSubrange(start...j)
        }
        return Data(out)
    }

    private static func firstIndex(of needle: [UInt8], in hay: [UInt8]) -> Int? {
        guard needle.count <= hay.count else { return nil }
        outer: for i in 0...(hay.count - needle.count) {
            for k in 0..<needle.count where hay[i + k] != needle[k] { continue outer }
            return i
        }
        return nil
    }

    /// The words, with line and paragraph separators as newlines and trailing
    /// blank space removed.
    static func plainText(_ data: Data) -> String {
        if let a = attributed(data) { return text(a) }
        return clean(strip(String(decoding: data, as: UTF8.self)))
    }

    /// The words of an attributed string. A raised verse number ("1James")
    /// gets a space after it, since the superscript is lost.
    static func text(_ a: NSAttributedString) -> String {
        var out = ""
        let ns = a.string as NSString
        a.enumerateAttributes(in: NSRange(location: 0, length: a.length)) { attrs, range, _ in
            let run = ns.substring(with: range)
            out += run
            let raised = ((attrs[.superscript] as? NSNumber)?.intValue ?? 0) > 0
                || ((attrs[.baselineOffset] as? NSNumber)?.doubleValue ?? 0) > 0
            let end = range.location + range.length
            if raised, !run.isEmpty, run.allSatisfy({ $0.isNumber || $0 == ":" || $0 == "-" }), end < ns.length,
               let next = Unicode.Scalar(ns.character(at: end)), !CharacterSet.whitespacesAndNewlines.contains(next) {
                out += " "
            }
        }
        return clean(out)
    }

    static func clean(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{2028}", with: "\n")
            .replacingOccurrences(of: "\u{2029}", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .replacingOccurrences(of: "\u{200B}", with: "")      // zero width marks ProPresenter leaves at chord anchors
            .replacingOccurrences(of: "\u{200C}", with: "")
            .replacingOccurrences(of: "\u{200D}", with: "")
            .replacingOccurrences(of: "\u{FEFF}", with: "")
        t = t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The style of the first run that holds words. Sizes are in the source's
    /// points; `scale` converts them to the 1920 by 1080 canvas.
    static func style(_ a: NSAttributedString, scale: Double = 1) -> TextStyle? {
        guard a.length > 0 else { return nil }
        let ns = a.string as NSString
        var at = 0
        while at < ns.length, let c = Unicode.Scalar(ns.character(at: at)),
              CharacterSet.whitespacesAndNewlines.contains(c) { at += 1 }
        if at >= ns.length { at = 0 }
        let attrs = a.attributes(at: at, effectiveRange: nil)
        var st = TextStyle()
        st.shadow = attrs[.shadow] != nil
        if let font = attrs[.font] as? NSFont {
            st.font = font.familyName ?? font.fontName
            st.size = max(8, (Double(font.pointSize) * scale).rounded())
            let traits = font.fontDescriptor.symbolicTraits
            st.italic = traits.contains(.italic)
            st.weight = weight(of: font)
        }
        if let color = attrs[.foregroundColor] as? NSColor, let c = color.usingColorSpace(.sRGB) {
            st.color = RGBA(r: Double(c.redComponent), g: Double(c.greenComponent),
                            b: Double(c.blueComponent), a: Double(c.alphaComponent))
        }
        if let p = attrs[.paragraphStyle] as? NSParagraphStyle {
            switch p.alignment {
            case .left, .justified: st.hAlign = .leading
            case .right: st.hAlign = .trailing
            case .center: st.hAlign = .center
            case .natural: st.hAlign = .leading
            @unknown default: st.hAlign = .center
            }
            st.lineSpacing = Double(p.lineSpacing) * scale
        }
        if let w = attrs[.strokeWidth] as? NSNumber, w.doubleValue != 0 {
            st.outline = abs(w.doubleValue) * Double(st.size) / 100
            if let oc = (attrs[.strokeColor] as? NSColor)?.usingColorSpace(.sRGB) {
                st.outlineColor = RGBA(r: Double(oc.redComponent), g: Double(oc.greenComponent),
                                       b: Double(oc.blueComponent), a: Double(oc.alphaComponent))
            }
        }
        return st
    }

    /// 100 to 900, from the font's own weight trait, or its name.
    static func weight(of font: NSFont) -> Int {
        let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
        if let w = (traits?[.weight] as? NSNumber)?.doubleValue {
            let table: [(Double, Int)] = [(-0.7, 100), (-0.5, 200), (-0.3, 300), (0.1, 400), (0.27, 500),
                                          (0.35, 600), (0.48, 700), (0.59, 800)]
            for (limit, value) in table where w < limit { return value }
            return 900
        }
        return weight(named: font.fontName)
    }

    static func weight(named name: String) -> Int {
        let n = name.lowercased()
        let table: [(String, Int)] = [("thin", 100), ("extralight", 200), ("ultralight", 200), ("light", 300),
                                      ("medium", 500), ("semibold", 600), ("demibold", 600), ("extrabold", 800),
                                      ("ultrabold", 800), ("heavy", 900), ("black", 900), ("bold", 700)]
        for (k, v) in table where n.contains(k) { return v }
        return 400
    }

    /// A last resort when AppKit cannot read the RTF: drop groups like the
    /// font table, control words and braces.
    static func strip(_ rtf: String) -> String {
        var out = ""
        var depthSkip: [Bool] = []
        var skip = false
        var i = rtf.startIndex
        while i < rtf.endIndex {
            let c = rtf[i]
            if c == "{" {
                depthSkip.append(skip)
                let rest = rtf[rtf.index(after: i)...]
                if rest.hasPrefix("\\fonttbl") || rest.hasPrefix("\\colortbl") || rest.hasPrefix("\\*")
                    || rest.hasPrefix("\\stylesheet") || rest.hasPrefix("\\expandedcolortbl") || rest.hasPrefix("\\info") {
                    skip = true
                }
                i = rtf.index(after: i)
            } else if c == "}" {
                skip = depthSkip.popLast() ?? false
                i = rtf.index(after: i)
            } else if c == "\\" {
                var j = rtf.index(after: i)
                guard j < rtf.endIndex else { break }
                let n = rtf[j]
                if n == "\\" || n == "{" || n == "}" {
                    if !skip { out.append(n) }
                    i = rtf.index(after: j); continue
                }
                if n == "\n" || n == "\r" {
                    if !skip { out.append("\n") }
                    i = rtf.index(after: j); continue
                }
                if n == "'" {
                    let h1 = rtf.index(after: j)
                    let h2 = h1 < rtf.endIndex ? rtf.index(after: h1) : h1
                    let end = h2 < rtf.endIndex ? rtf.index(after: h2) : h2
                    if !skip, let v = UInt8(rtf[h1..<end], radix: 16) {
                        // Windows-1252, close enough to Latin-1 for the words
                        let d = Data([v])
                        out.append(String(data: d, encoding: .windowsCP1252) ?? String(Character(Unicode.Scalar(v))))
                    }
                    i = end; continue
                }
                var word = ""
                while j < rtf.endIndex, rtf[j].isLetter { word.append(rtf[j]); j = rtf.index(after: j) }
                var num = ""
                if j < rtf.endIndex, rtf[j] == "-" { num.append("-"); j = rtf.index(after: j) }
                while j < rtf.endIndex, rtf[j].isNumber { num.append(rtf[j]); j = rtf.index(after: j) }
                if j < rtf.endIndex, rtf[j] == " " { j = rtf.index(after: j) }
                if !skip {
                    switch word {
                    case "par", "line": out.append("\n")
                    case "tab": out.append("\t")
                    case "u":
                        if let v = Int(num) {
                            let code = v < 0 ? v + 65536 : v
                            if let s = Unicode.Scalar(code) { out.append(Character(s)) }
                        }
                    default: break
                    }
                }
                i = j
            } else {
                if !skip && c != "\n" && c != "\r" { out.append(c) }
                i = rtf.index(after: i)
            }
        }
        return out
    }
}
