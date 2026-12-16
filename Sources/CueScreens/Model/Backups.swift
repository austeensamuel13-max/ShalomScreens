import Foundation
import Observation

/// Automatic backups of the library's own data: show.json and the Presentations folder,
/// never media (a church's slides and settings are often under 1 MB; its media folder can be tens of GB).
/// One a day (and at launch when the last is older than that), the newest 30 kept, in
/// <library>/Backups/<yyyy-MM-dd HH.mm>/.
@MainActor
@Observable
final class Backups {
    static let shared = Backups()

    struct Entry: Identifiable, Hashable {
        var id: String { folder.lastPathComponent }
        var folder: URL
        var date: Date
        var presentations: Int
        var note: String
    }

    private(set) var entries: [Entry] = []
    private(set) var lastError: String?
    static let keep = 30
    static let every: TimeInterval = 20 * 3600
    @ObservationIgnored private var timer: Timer?

    var folder: URL { Store.shared.root.appendingPathComponent("Backups") }

    private static let stamp: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd HH.mm.ss"; return f
    }()

    /// At launch: a backup if the last is old, then a check every hour.
    func start() {
        guard !Store.readOnly else { return }
        refresh()
        backUpIfDue()
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in
            MainActor.assumeIsolated { Backups.shared.backUpIfDue() }
        }
    }

    func backUpIfDue() {
        if let last = entries.first?.date, Date().timeIntervalSince(last) < Self.every { return }
        backUp(note: "daily")
    }

    /// Saves what's pending, then copies show.json and Presentations. Returns the new backup's folder.
    @discardableResult
    func backUp(note: String) -> URL? {
        let store = Store.shared
        guard !Store.readOnly else { return nil }
        store.saveNow()
        let fm = FileManager.default
        // Never the folder of another backup made the same second: a failed copy removes only its own.
        let stamp = Self.stamp.string(from: Date())
        var dest = folder.appendingPathComponent(stamp)
        var n = 2
        while fm.fileExists(atPath: dest.path) { dest = folder.appendingPathComponent("\(stamp) (\(n))"); n += 1 }
        do {
            try fm.createDirectory(at: dest, withIntermediateDirectories: true)
            let show = store.root.appendingPathComponent("show.json")
            if fm.fileExists(atPath: show.path) { try fm.copyItem(at: show, to: dest.appendingPathComponent("show.json")) }
            let pres = store.root.appendingPathComponent("Presentations")
            if fm.fileExists(atPath: pres.path) { try fm.copyItem(at: pres, to: dest.appendingPathComponent("Presentations")) }
            try Data(note.utf8).write(to: dest.appendingPathComponent("note.txt"))
            lastError = nil
        } catch {
            lastError = "The backup could not be made: \(error.localizedDescription)"
            Live.shared.log("Library: \(lastError!)")
            try? fm.removeItem(at: dest)
            return nil
        }
        prune()
        refresh()
        return dest
    }

    /// The newest `keep`; older ones go to the Trash.
    private func prune() {
        let all = list()
        for e in all.dropFirst(Self.keep) { try? FileManager.default.trashItem(at: e.folder, resultingItemURL: nil) }
    }

    func refresh() { entries = list() }

    private func list() -> [Entry] {
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return dirs.compactMap { d -> Entry? in
            guard let date = Self.stamp.date(from: String(d.lastPathComponent.prefix(19))) else { return nil }
            let n = ((try? fm.contentsOfDirectory(atPath: d.appendingPathComponent("Presentations").path)) ?? []).filter { $0.hasSuffix(".json") }.count
            let note = (try? String(contentsOf: d.appendingPathComponent("note.txt"), encoding: .utf8)) ?? ""
            return Entry(folder: d, date: date, presentations: n, note: note)
        }
        .sorted { $0.date != $1.date ? $0.date > $1.date : $0.folder.lastPathComponent > $1.folder.lastPathComponent }
    }

    /// Reads a backup back as a library snapshot.
    static func read(_ e: Entry) throws -> Store.Snapshot {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        let show = try dec.decode(ShowConfig.self, from: Data(contentsOf: e.folder.appendingPathComponent("show.json")))
        let dir = e.folder.appendingPathComponent("Presentations")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let ps = files.filter { $0.pathExtension == "json" }.compactMap { try? dec.decode(Presentation.self, from: Data(contentsOf: $0)) }
        return Store.Snapshot(show: show, presentations: ps)
    }

    /// Puts a backup in place of the library: a backup of now first, then one undo step.
    func restore(_ e: Entry) throws {
        let snap = try Self.read(e)
        backUp(note: "before restoring \(e.id)")
        Store.shared.restoreLibrary(snap, name: "Restore backup")
        Live.shared.log("Library: restored the backup from \(e.id)")
        refresh()
    }
}
