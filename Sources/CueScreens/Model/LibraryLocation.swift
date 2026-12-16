import Foundation
import AppKit

/// Where the library lives. Documents/Churchfront Screens unless the operator chose another folder
/// (Settings, Library and Backups), saved as `libraryPath`. A Mac that already has Documents/CueScreens
/// (the folder's earlier name) keeps using it, so an existing library is never moved or left behind.
/// A chosen folder that isn't there at launch (a drive unplugged, a cloud folder not synced) is asked
/// about, never replaced by an empty library.
enum LibraryLocation {
    static let key = "libraryPath"
    static let folderName = "Churchfront Screens"
    static let earlierFolderName = "CueScreens"

    /// The app's own folder inside `base` (Documents, Movies): the earlier CueScreens folder while one is there,
    /// since it holds a library or recordings already, otherwise Churchfront Screens.
    static func appFolder(in base: URL) -> URL {
        let earlier = base.appendingPathComponent(earlierFolderName)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: earlier.path, isDirectory: &isDir), isDir.boolValue { return earlier }
        return base.appendingPathComponent(folderName)
    }

    static var defaultRoot: URL {
        appFolder(in: FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0])
    }

    /// "Documents/Churchfront Screens" (or the earlier name), for buttons and messages.
    static var defaultName: String { "Documents/" + defaultRoot.lastPathComponent }

    /// Recordings go in Movies, in the app's folder there.
    static var recordingsFolder: URL {
        appFolder(in: FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0])
    }
    static var chosen: String? { UserDefaults.standard.string(forKey: key) }
    static var isCustom: Bool { chosen != nil }

    static func isLibrary(_ url: URL) -> Bool {
        let fm = FileManager.default
        return fm.fileExists(atPath: url.appendingPathComponent("show.json").path)
            || fm.fileExists(atPath: url.appendingPathComponent("Presentations").path)
    }

    private static var isEngine: Bool { ProcessInfo.processInfo.environment["CUESCREENS_ENGINE"] != nil }
    private static var isTest: Bool { ProcessInfo.processInfo.environment.keys.contains { $0.hasPrefix("CUESCREENS_") && $0.hasSuffix("TEST") } }

    /// The library folder for this launch.
    static func resolve() -> URL {
        guard let path = chosen else { return defaultRoot }
        let url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue { return url }
        // The engine follows the app; tests never ask.
        if isEngine || isTest || !Thread.isMainThread { return url }
        while true {
            let a = NSAlert()
            a.messageText = "Your Churchfront Screens library isn't where it was"
            a.informativeText = "It's set to \(path), and that folder can't be found. It may be on a drive that's unplugged, or in a cloud folder that hasn't synced yet."
            a.addButton(withTitle: "Try Again")
            a.addButton(withTitle: "Choose…")
            a.addButton(withTitle: "Use \(defaultName)")
            a.addButton(withTitle: "Quit")
            switch a.runModal() {
            case .alertFirstButtonReturn:
                if FileManager.default.fileExists(atPath: path) { return url }
            case .alertSecondButtonReturn:
                let panel = NSOpenPanel()
                panel.message = "Choose the folder your Churchfront Screens library is in"
                panel.canChooseFiles = false; panel.canChooseDirectories = true
                if panel.runModal() == .OK, let u = panel.url {
                    UserDefaults.standard.set(u.path, forKey: key)
                    return u
                }
            case .alertThirdButtonReturn:
                UserDefaults.standard.removeObject(forKey: key)
                return defaultRoot
            default:
                exit(0)
            }
        }
    }

    // MARK: Changing it (Settings)

    enum Change { case move(to: URL), open(URL), useDefault }

    /// Copies the library's own files (slides, settings, backups, its Media folder) to `dest`.
    /// The library where it was is left as it is.
    static func copyLibrary(from src: URL, to dest: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        for name in ["show.json", "Presentations", "Backups", "Media"] {
            let s = src.appendingPathComponent(name), d = dest.appendingPathComponent(name)
            guard fm.fileExists(atPath: s.path), !fm.fileExists(atPath: d.path) else { continue }
            try fm.copyItem(at: s, to: d)
        }
    }

    /// Where a move into `folder` puts the library: the folder itself when it's empty, else a
    /// Churchfront Screens folder inside it.
    static func moveTarget(in folder: URL) -> URL {
        let items = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }
        return items.isEmpty ? folder : folder.appendingPathComponent(folderName)
    }

    static func set(_ url: URL?) {
        if let url, url.standardizedFileURL.path != defaultRoot.standardizedFileURL.path {
            UserDefaults.standard.set(url.path, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

/// One Mac at a time. A small file in the library says which Mac has it open, refreshed every
/// minute and removed on quit. Another Mac (or another copy here) opening it is warned, and can open
/// it without saving.
enum LibraryLock {
    static let name = ".cuescreens-open"
    static var host: String { Host.current().localizedName ?? ProcessInfo.processInfo.hostName }
    nonisolated(unsafe) private static var timer: Timer?
    nonisolated(unsafe) private static var file: URL?

    struct Holder { var host: String; var pid: Int32; var at: Date }

    static func holder(_ root: URL) -> Holder? {
        guard let d = try? Data(contentsOf: root.appendingPathComponent(name)),
              let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let h = o["host"] as? String, let pid = (o["pid"] as? NSNumber)?.int32Value,
              let t = o["at"] as? Double else { return nil }
        return Holder(host: h, pid: pid, at: Date(timeIntervalSince1970: t))
    }

    /// Someone else has it open now: another Mac that refreshed the file in the last three
    /// minutes, or another running process on this one.
    static func otherHolder(_ root: URL) -> Holder? {
        guard let h = holder(root) else { return nil }
        if h.host == host { return (h.pid != getpid() && kill(h.pid, 0) == 0) ? h : nil }
        return Date().timeIntervalSince(h.at) < 180 ? h : nil
    }

    /// At launch: warns when another Mac has the library, then holds it. Returns false to open
    /// without saving.
    static func acquire(_ root: URL) -> Bool {
        let env = ProcessInfo.processInfo.environment
        if env["CUESCREENS_ENGINE"] != nil || env.keys.contains(where: { $0.hasPrefix("CUESCREENS_") && $0.hasSuffix("TEST") }) { return true }
        if let h = otherHolder(root), Thread.isMainThread {
            let a = NSAlert()
            a.messageText = "This library is open on \(h.host == host ? "another copy of Churchfront Screens on this Mac" : h.host)"
            a.informativeText = "If both save, one will write over the other's changes. Open it without saving here, or open it anyway if \(h.host == host ? "that copy" : h.host) is finished with it."
            a.addButton(withTitle: "Open Without Saving")
            a.addButton(withTitle: "Open Anyway")
            a.addButton(withTitle: "Quit")
            switch a.runModal() {
            case .alertFirstButtonReturn: return false
            case .alertSecondButtonReturn: break
            default: exit(0)
            }
        }
        file = root.appendingPathComponent(name)
        touch()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in touch() }
        return true
    }

    private static func touch() {
        guard let file else { return }
        let o: [String: Any] = ["host": host, "pid": Int(getpid()), "at": Date().timeIntervalSince1970]
        try? JSONSerialization.data(withJSONObject: o).write(to: file, options: .atomic)
    }

    /// On quit: lets the next Mac open it without a warning.
    static func release() {
        timer?.invalidate()
        guard let file, let h = holder(file.deletingLastPathComponent()), h.host == host, h.pid == getpid() else { return }
        try? FileManager.default.removeItem(at: file)
    }
}
