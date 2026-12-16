import Foundation

/// Google Docs, Slides and Sheets, for read_document.
///
/// A Google file does not live on the Mac: Google Drive leaves a small
/// shortcut (.gdoc, .gslides, .gsheet) holding its id. Either that or a
/// docs.google.com link is turned into Google's own export URL. That works
/// for files shared as "anyone with the link"; a private file returns
/// Google's sign-in page instead, and the operator is told how to share or
/// download it.
enum GoogleDocs {
    enum Kind: String { case document, presentation, spreadsheets }

    struct Ref: Hashable {
        var kind: Kind
        var id: String
        var exportURL: URL {
            switch kind {
            case .document: URL(string: "https://docs.google.com/document/d/\(id)/export?format=txt")!
            case .presentation: URL(string: "https://docs.google.com/presentation/d/\(id)/export/txt")!
            case .spreadsheets: URL(string: "https://docs.google.com/spreadsheets/d/\(id)/export?format=csv")!
            }
        }
        var noun: String {
            switch kind { case .document: "Google Doc"; case .presentation: "Google Slides deck"; case .spreadsheets: "Google Sheet" }
        }
    }

    enum Failure: LocalizedError {
        case privateFile(String), failed(String)
        var errorDescription: String? {
            switch self {
            case .privateFile(let noun):
                "That \(noun) is private, so I can't open it. In Google, either share it as anyone with the link, or choose File, Download, and drop the downloaded file here."
            case .failed(let s): s
            }
        }
    }

    /// Google links in a message.
    static func refs(in text: String) -> [Ref] {
        let re = try! NSRegularExpression(pattern: "https?://docs\\.google\\.com/(document|presentation|spreadsheets)/d/([A-Za-z0-9_-]{20,})")
        let ns = text as NSString
        var out: [Ref] = []
        for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            if let kind = Kind(rawValue: ns.substring(with: m.range(at: 1))) {
                let r = Ref(kind: kind, id: ns.substring(with: m.range(at: 2)))
                if !out.contains(r) { out.append(r) }
            }
        }
        return out
    }

    /// A Google Drive shortcut file: JSON with "doc_id", or a "url".
    static func ref(fromShortcut url: URL) -> Ref? {
        let kind: Kind
        switch url.pathExtension.lowercased() {
        case "gdoc": kind = .document
        case "gslides": kind = .presentation
        case "gsheet": kind = .spreadsheets
        default: return nil
        }
        guard let d = try? Data(contentsOf: url), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return nil }
        if let id = o["doc_id"] as? String, !id.isEmpty { return Ref(kind: kind, id: id) }
        if let link = o["url"] as? String {
            if let r = refs(in: link).first { return r }
            if let comps = URLComponents(string: link), let id = comps.queryItems?.first(where: { $0.name == "id" })?.value {
                return Ref(kind: kind, id: id)
            }
        }
        return nil
    }

    static func text(_ ref: Ref) async throws -> String {
        var req = URLRequest(url: ref.exportURL)
        req.timeoutInterval = 30
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = resp as? HTTPURLResponse
        let type = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
        // A private file lands on Google's sign-in page (HTML) or a 401/403.
        if http?.url?.host?.contains("accounts.google.com") == true || type.contains("text/html") || [401, 403].contains(http?.statusCode ?? 0) {
            throw Failure.privateFile(ref.noun)
        }
        guard http?.statusCode == 200, let s = String(data: data, encoding: .utf8) else {
            throw Failure.failed("Google didn't return that \(ref.noun) (\(http?.statusCode ?? 0)).")
        }
        return s.replacingOccurrences(of: "\u{FEFF}", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
