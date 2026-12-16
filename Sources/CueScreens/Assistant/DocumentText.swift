import Foundation
import AppKit
import PDFKit

/// The words in a document, whatever made it: Pages, Word, RTF, PDF, text,
/// or Google (a Drive shortcut or a docs.google.com link).
@MainActor
enum DocumentText {
    enum Failure: LocalizedError {
        case unreadable(String)
        var errorDescription: String? { if case .unreadable(let s) = self { return s }; return nil }
    }

    /// Where a church's own documents usually are: Documents, Desktop, Downloads, iCloud Drive, the cloud drive
    /// folders (OneDrive, Dropbox, Google Drive), external drives and this library. Claude reads these freely;
    /// anywhere else (hidden folders, Library, system folders) the operator is asked first (AssistantTools.run).
    static func isUsualPlace(_ pathOrLink: String) -> Bool {
        if !GoogleDocs.refs(in: pathOrLink).isEmpty { return true }
        let path = URL(fileURLWithPath: (pathOrLink as NSString).expandingTildeInPath).standardizedFileURL.resolvingSymlinksInPath().path
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let parts = path.split(separator: "/")
        if parts.contains(where: { $0.hasPrefix(".") }) { return false }
        let places = ["Documents", "Desktop", "Downloads", "Library/Mobile Documents", "Library/CloudStorage"].map { home + "/" + $0 + "/" }
            + ["/Volumes/", Store.shared.root.standardizedFileURL.path + "/"]
        return places.contains { path.hasPrefix($0) }
    }

    static func read(_ pathOrLink: String) async throws -> String {
        if let ref = GoogleDocs.refs(in: pathOrLink).first { return try await GoogleDocs.text(ref) }
        let url = URL(fileURLWithPath: (pathOrLink as NSString).expandingTildeInPath)
        guard FileManager.default.fileExists(atPath: url.path) else { throw Failure.unreadable("There's no file at \(pathOrLink).") }
        if let ref = GoogleDocs.ref(fromShortcut: url) { return try await GoogleDocs.text(ref) }
        let ext = url.pathExtension.lowercased()
        if ext == "pages", let t = PagesReader.read(url).text { return t }
        if ext == "pdf", let t = PDFDocument(url: url)?.string, !t.isEmpty { return t }
        if let t = Connector.readText(url), !t.isEmpty { return t }
        throw Failure.unreadable("I couldn't read the words in \(url.lastPathComponent). Export it as PDF or Word and try again.")
    }
}
