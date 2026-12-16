import Foundation
import AppKit
import Observation

/// The library on disk:
///   ~/Documents/CueScreens/Presentations/<name>.json one per presentation, named as in the app (
///                                                    the id inside the file is what counts)
///   ~/Documents/CueScreens/show.json                 everything else
///   ~/Documents/CueScreens/Media/                    copied media, when asked
/// The remote password is kept in UserDefaults, never in show.json.
@Observable
final class Store {
    static let shared = Store()

    var presentations: [Presentation] = []
    var show = ShowConfig()

    let root: URL
    private var presentationsDir: URL { root.appendingPathComponent("Presentations") }
    private var showFile: URL { root.appendingPathComponent("show.json") }
    var mediaDir: URL { root.appendingPathComponent("Media") }

    @ObservationIgnored private var dirty = Set<UUID>()
    /// Each presentation's file name in Presentations, as it is on disk now.
    @ObservationIgnored private var fileNames: [UUID: String] = [:]
    @ObservationIgnored private var showDirty = false
    @ObservationIgnored private var saveTimer: Timer?

    init(root: URL? = nil) {
        if let root {
            self.root = root
        } else {
            if let env = ProcessInfo.processInfo.environment["CUESCREENS_LIBRARY"] {
                self.root = URL(fileURLWithPath: env)
            } else {
                self.root = LibraryLocation.resolve()      // documents/CueScreens unless another was chosen
            }
            // Another Mac with it open is warned about; it can be opened without saving.
            if !LibraryLock.acquire(self.root) {
                Store.readOnly = true
                Store.openedWithoutSaving = true
            }
        }
        load()
    }

    // MARK: Loading

    /// Media paths are absolute, so a library copied from another (an earlier build, a test copy, a
    /// new Mac) still points at the old library's Media folder, and breaks once that folder goes. A path into
    /// another library's Media folder is pointed at the same file in this library's, when it is there.
    func remapMedia(_ data: Data) -> (Data, Bool) {
        guard var text = String(data: data, encoding: .utf8) else { return (data, false) }
        let mine = mediaDir.path
        let re = try! NSRegularExpression(pattern: #""path"\s*:\s*"((?:[^"\\]|\\.)*?)\\?/Media\\?/((?:[^"\\]|\\.)*)""#)
        var changed = false
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let r1 = Range(m.range(at: 1), in: text), let r2 = Range(m.range(at: 2), in: text) else { continue }
            let lib = text[r1].replacingOccurrences(of: "\\/", with: "/")
            let rest = text[r2].replacingOccurrences(of: "\\/", with: "/")
            guard lib + "/Media" != mine, FileManager.default.fileExists(atPath: mine + "/" + rest),
                  let whole = Range(m.range, in: text) else { continue }
            let path = (mine + "/" + rest).replacingOccurrences(of: "/", with: "\\/")
            text.replaceSubrange(whole, with: "\"path\" : \"\(path)\"")
            changed = true
        }
        return changed ? (Data(text.utf8), true) : (data, false)
    }

    func load() {
        let fm = FileManager.default
        try? fm.createDirectory(at: presentationsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: mediaDir, withIntermediateDirectories: true)
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601

        // A show.json that is there but can't be read (permissions, a cloud copy not
        // downloaded, a disk error) is not a first launch: the app runs on the
        // defaults and never writes over that file this session.
        let showMissing = !fm.fileExists(atPath: showFile.path)
        var unreadable = false
        if !showMissing, (try? Data(contentsOf: showFile)) == nil {
            do { _ = try Data(contentsOf: showFile) } catch {
                unreadable = true
                showFileLocked = true
                report("show.json could not be read (\(error.localizedDescription)). Running on defaults; it will not be saved over.")
            }
        }
        if unreadable {
            show = Defaults.show()
            showDirty = false
        } else if let raw = try? Data(contentsOf: showFile) {
            let (data, moved) = remapMedia(raw)
            if moved { showDirty = true }
            do {
                show = try dec.decode(ShowConfig.self, from: data)
            } catch {
                // Never overwrite a file we could not read: move it aside first.
                let aside = root.appendingPathComponent("show.unreadable-\(Int(Date().timeIntervalSince1970)).json")
                try? fm.moveItem(at: showFile, to: aside)
                show = Defaults.show()
                showDirty = true
            }
        } else {
            show = Defaults.show()
            showDirty = true
        }
        show.control.remotePassword = Self.loadRemotePassword()
        // Who may control this Mac from the network is this Mac's setting, not the library's: a library someone
        // shares can't open the app to their network. The first load keeps what the library had (older libraries
        // were reachable from the network), and from then on this Mac's setting wins.
        let ud = UserDefaults.standard
        if ud.object(forKey: "allowRemoteControl") != nil {
            show.control.allowRemoteControl = ud.bool(forKey: "allowRemoteControl")
            show.control.allowedHosts = ud.stringArray(forKey: "allowedHosts") ?? []
        } else {
            ud.set(show.control.allowRemoteControl, forKey: "allowRemoteControl")
            ud.set(show.control.allowedHosts, forKey: "allowedHosts")
        }
        SoftLoop.shared.setEnabled(show.softLoops)
        // Follow the singer always opens switched off; the operator turns it on for the
        // service that wants it, so it never starts listening on its own.
        if show.control.vocalEnabled { show.control.vocalEnabled = false; showDirty = true }

        var list: [Presentation] = []
        let files = (try? fm.contentsOfDirectory(at: presentationsDir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" {
            if let raw = try? Data(contentsOf: f) {
                let (data, moved) = remapMedia(raw)
                if let p = try? dec.decode(Presentation.self, from: data) {
                    list.append(p)
                    fileNames[p.id] = f.lastPathComponent
                    if moved { dirty.insert(p.id) }
                }
            }
        }
        if list.isEmpty && showDirty && !showFileLocked && showMissing {
            // First launch: a starter library.
            list = Defaults.presentations(themes: show.themes)
            list.forEach { dirty.insert($0.id) }
            show.playlists = Defaults.playlists(list)
        }
        list = list.map(Self.muteOldColors)
        if !show.themes.isEmpty { seedTypeThemes(&list) }
        presentations = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        // Files still named by id (or by an old name) are renamed after their presentation by the save below.
        for p in presentations where fileNames[p.id] != fileName(for: p) { dirty.insert(p.id) }
        Defaults.repair(&show)
        saveNow()
        lastShow = show
    }

    /// Groups still on the first, brighter defaults move to the muted ones.
    static func muteOldColors(_ p: Presentation) -> Presentation {
        let old = ["#3E7BFA", "#E0445A", "#F59E0B", "#8B5CF6", "#14B8A6", "#64748B", "#0EA5E9", "#EC4899",
                   "#CAE7F9", "#22C55E", "#EAB308", "#94A3B8"].compactMap(RGBA.init(hex:))
        var p = p
        for i in p.groups.indices where old.contains(where: { abs($0.r - p.groups[i].color.r) < 0.002 && abs($0.g - p.groups[i].color.g) < 0.002 && abs($0.b - p.groups[i].color.b) < 0.002 }) {
            p.groups[i].color = SlideGroup.defaultColor(for: p.groups[i].name)
        }
        return p
    }

    // MARK: Lookups

    func presentation(_ id: UUID?) -> Presentation? {
        guard let id else { return nil }
        return presentations.first { $0.id == id }
    }
    func theme(_ id: UUID?) -> Theme? {
        guard let id else { return nil }
        return show.themes.first { $0.id == id }
    }
    var defaultTheme: Theme { show.themes.first ?? Theme(name: "Default") }
    /// The theme a type of presentation is drawn with unless it picks its own.
    func typeTheme(_ kind: PresentationKind) -> Theme? { theme(show.typeThemes?[kind.rawValue]) }
    /// The theme a presentation is drawn with: its own override, else its type's, else the first.
    func theme(for p: Presentation) -> Theme { withBuild(baseTheme(for: p), of: p) }
    /// The theme as chosen, before the presentation's own build is put on it.
    func baseTheme(for p: Presentation) -> Theme { theme(p.themeID) ?? typeTheme(p.kind) ?? defaultTheme }
    /// A theme with the presentation's build for every slide in place of the theme's.
    func withBuild(_ t: Theme, of p: Presentation) -> Theme {
        var t = t
        switch p.build {
        case nil, .theme?: break
        case .off?: t.text.animation = nil
        case .own(let a)?: t.text.animation = a
        }
        return t
    }
    func setTypeTheme(_ kind: PresentationKind, _ id: UUID?) {
        editShow { s in
            var m = s.typeThemes ?? [:]
            m[kind.rawValue] = id
            s.typeThemes = m
        }
    }

    /// First run with type themes: each type gets the theme its presentations
    /// were made with, and those presentations then follow it, so nothing on screen moves.
    /// A presentation on any other theme keeps it as its override.
    private func seedTypeThemes(_ list: inout [Presentation]) {
        guard show.typeThemes == nil else { return }
        func named(_ test: (String) -> Bool) -> UUID? { show.themes.first { test($0.name.lowercased()) }?.id }
        let lyrics = theme(Defaults.lyricsThemeID)?.id ?? named { $0.contains("lyric") || $0.contains("worship") }
        let message = theme(Defaults.messageThemeID)?.id ?? named { $0.contains("sermon") || $0.contains("message") }
        let scripture = named { $0.contains("scripture") } ?? message
        var m: [String: UUID] = [:]
        m[PresentationKind.song.rawValue] = lyrics ?? defaultTheme.id
        m[PresentationKind.message.rawValue] = message ?? defaultTheme.id
        m[PresentationKind.announcement.rawValue] = message ?? defaultTheme.id
        m[PresentationKind.scripture.rawValue] = scripture ?? defaultTheme.id
        m[PresentationKind.other.rawValue] = defaultTheme.id
        show.typeThemes = m
        showDirty = true
        for i in list.indices where list[i].themeID != nil && list[i].themeID == m[list[i].kind.rawValue] {
            list[i].themeID = nil
            dirty.insert(list[i].id)
        }
    }
    func playlist(_ id: UUID?) -> Playlist? { show.playlists.first { $0.id == id } }
    /// Playlists as they are numbered: the newest is 1 and every older
    /// one moves down, so a church that builds one service a week always runs
    /// playlist 1, and Playback or CueStack can say "playlist 1" every week.
    /// They are kept oldest first, so this is that list turned around.
    var numberedPlaylists: [Playlist] { show.playlists.reversed() }
    /// A playlist's number in that order, 1 based.
    func playlistNumber(_ id: UUID?) -> Int? { numberedPlaylists.firstIndex { $0.id == id }.map { $0 + 1 } }

    /// The service to open on: the next one coming up, else the latest one.
    /// Undated playlists come last, so the starter never wins over a real Sunday.
    /// The service for the setlist selected in Churchfront Director, when Director is followed (ServiceSync).
    @ObservationIgnored var directorPlaylistID: UUID?
    var currentPlaylist: Playlist? {
        if let id = directorPlaylistID, let pl = playlist(id) { return pl }
        let today = Calendar.current.startOfDay(for: Date())
        let dated = show.playlists.filter { $0.date != nil }
        if let next = dated.filter({ $0.date! >= today }).min(by: { $0.date! < $1.date! }) { return next }
        return dated.max(by: { $0.date! < $1.date! }) ?? numberedPlaylists.first
    }
    func look(_ id: UUID?) -> Look? { show.looks.first { $0.id == id } }
    var currentLook: Look { look(show.lookID) ?? show.looks.first ?? Look(name: "Default") }
    /// The layout a stage screen shows: one a slide put up, else the look's, else the screen's own.
    @MainActor func stageLayoutID(for screen: ScreenConfig?) -> UUID? {
        guard let screen else { return nil }
        return Live.shared.stageLayouts[screen.id] ?? currentLook.look(for: screen.id).stageLayoutID ?? screen.stageLayoutID
    }
    func stageLayout(_ id: UUID?) -> StageLayout? { show.stageLayouts.first { $0.id == id } }

    // MARK: Editing

    /// Marks the slides whose cues changed with who changed them, unless the change sets it itself.
    private static func stampCues(_ p: inout Presentation, from old: Presentation?) {
        let who = connectorActing ? "ai" : "you"
        var was: [UUID: Slide] = [:]
        for g in old?.groups ?? [] { for s in g.slides { was[s.id] = s } }
        for gi in p.groups.indices {
            for si in p.groups[gi].slides.indices {
                let s = p.groups[gi].slides[si]
                guard !s.actions.isEmpty || was[s.id] != nil else { continue }
                if let w = was[s.id] { if w.actions != s.actions && w.cuesBy == s.cuesBy { p.groups[gi].slides[si].cuesBy = who } }
                else if !s.actions.isEmpty && s.cuesBy == nil { p.groups[gi].slides[si].cuesBy = who }
            }
        }
    }

    /// The same for macros.
    private static func stampSteps(_ s: inout ShowConfig, from old: ShowConfig) {
        let who = connectorActing ? "ai" : "you"
        let was = Dictionary(old.macros.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for i in s.macros.indices {
            let m = s.macros[i]
            if let w = was[m.id] { if w.actions != m.actions && w.stepsBy == m.stepsBy { s.macros[i].stepsBy = who } }
            else if m.stepsBy == nil { s.macros[i].stepsBy = who }
        }
    }

    func update(_ p: Presentation) {
        var p = p
        p.modified = Date()
        if let i = presentations.firstIndex(where: { $0.id == p.id }) {
            let old = presentations[i]
            if undoPaused == 0 { Self.stampCues(&p, from: old) }
            recordUndo(p.id.uuidString, name: "Edited \(p.name)", before: snapshot()) { $0.update(old) }
            presentations[i] = p
            // The live cues hold play order indexes: keep them on the same slide.
            let new = p
            onMain { Live.shared.presentationChanged(from: old, to: new) }
        } else {
            let id = p.id
            if undoPaused == 0 { Self.stampCues(&p, from: nil) }
            recordUndo(id.uuidString, name: "Added \(p.name)", before: snapshot()) { $0.delete(id) }
            presentations.append(p)
            presentations.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
        dirty.insert(p.id)
        scheduleSave()
        Store.changed?(.presentation(p.id))
    }

    /// The screens engine never saves: the app owns the library. It takes the
    /// app's edits as they happen, without marking anything to save.
    nonisolated(unsafe) static var readOnly = false
    /// Opened while another Mac had it; nothing is saved this session.
    nonisolated(unsafe) static var openedWithoutSaving = false
    /// Every edit, for the screens engine link: a presentation, one deleted, or the show.
    enum Change { case presentation(UUID), deleted(UUID), show }
    nonisolated(unsafe) static var changed: ((Change) -> Void)?

    func adopt(_ p: Presentation) {
        if let i = presentations.firstIndex(where: { $0.id == p.id }) { presentations[i] = p } else {
            presentations.append(p)
            presentations.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        }
    }
    func adoptDelete(_ id: UUID) { presentations.removeAll { $0.id == id } }
    func adoptShow(_ s: ShowConfig) { show = s; lastShow = s; onMain { Live.shared.playlistsChanged() } }

    func delete(_ id: UUID) {
        if let old = presentation(id) { recordUndo("delete " + id.uuidString, name: "Deleted \(old.name)", before: snapshot()) { $0.update(old) } }
        presentations.removeAll { $0.id == id }
        // Moved to the Trash, so a mistake can be undone in Finder.
        let f = presentationsDir.appendingPathComponent(fileNames[id] ?? "\(id.uuidString).json")
        if !Store.readOnly {
            try? FileManager.default.trashItem(at: f, resultingItemURL: nil)
            fileNames[id] = nil
        }
        for i in show.playlists.indices {
            show.playlists[i].items.removeAll { if case .presentation(id) = $0.kind { return true }; return false }
        }
        showChanged()
        Store.changed?(.deleted(id))
    }

    func editShow(_ body: (inout ShowConfig) -> Void) {
        body(&show)
        showChanged()
    }

    func showChanged() {
        if show.softLoops != lastShow.softLoops { SoftLoop.shared.setEnabled(show.softLoops) }
        let before = lastShow
        if undoPaused == 0 { Self.stampSteps(&show, from: before) }
        recordUndo("show", name: ChangeEntry.describe(before, show), before: Snapshot(show: before, presentations: presentations)) { $0.restoreShow(before) }
        lastShow = show
        showDirty = true
        onMain { Live.shared.playlistsChanged() }     // playlist item indexes follow their items
        scheduleSave()
        Store.changed?(.show)
    }

    // MARK: Undo

    /// Edit > Undo outside the slide editor: every change the operator makes to the library (a deleted song, a
    /// playlist reordered, a theme changed) steps back. A burst of changes to one thing (a drag, a run of typing)
    /// is one step, as in the editor. Only changes made by the operator's own clicks and keys are kept:
    /// Director, the remote, the assistant and the engine change the library without becoming undo steps.
    @ObservationIgnored let undoManager: UndoManager = {
        let u = UndoManager()
        u.levelsOfUndo = 200
        return u
    }()
    @ObservationIgnored private var lastShow = ShowConfig()
    @ObservationIgnored private var undoPaused = 0
    @ObservationIgnored private var lastUndoKey = ""
    @ObservationIgnored private var lastUndoAt = Date.distantPast

    /// Changes made inside `body` never become undo steps (the live engine's own bookkeeping).
    func withoutUndo(_ body: () -> Void) {
        undoPaused += 1
        defer { undoPaused -= 1 }
        body()
    }

    private func recordUndo(_ key: String, name: @autoclosure () -> String = "", before: @autoclosure () -> Snapshot? = nil, _ inverse: @escaping (Store) -> Void) {
        guard Thread.isMainThread, !Store.readOnly, undoPaused == 0 else { return }
        let u = undoManager
        if !u.isUndoing && !u.isRedoing {
            guard Self.operatorIsActing() else { return }
            // Later changes in the same burst keep the first step's snapshot.
            if key == lastUndoKey, Date().timeIntervalSince(lastUndoAt) < 0.8 { lastUndoAt = Date(); return }
            lastUndoKey = key
            lastUndoAt = Date()
            lastOperatorStepAt = Date()
            if let b = before() { let n = name(); if !n.isEmpty { logChange(ChangeEntry(who: .you, name: n, before: b)) } }
        } else {
            lastUndoKey = ""
        }
        u.registerUndo(withTarget: self) { inverse($0) }
    }

    /// True while the app is answering a click, drag or key the operator just made, so changes that arrive from
    /// the network or a timer are left out of undo.
    nonisolated(unsafe) static var testActing = false     // MacKeysSelfTest stands in for the operator
    /// Runs `body` as if the operator did it (self-tests).
    static func withTestActing(_ body: () -> Void) { let was = testActing; testActing = true; body(); testActing = was }
    /// True while a connector tool runs (its changes become one undo step, below).
    nonisolated(unsafe) static var connectorActing = false
    private static func operatorIsActing() -> Bool {
        if testActing { return true }
        guard let e = NSApp?.currentEvent else { return false }
        let input: Set<NSEvent.EventType> = [.keyDown, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown,
                                             .rightMouseUp, .otherMouseDown, .otherMouseUp, .scrollWheel]
        return input.contains(e.type) && ProcessInfo.processInfo.systemUptime - e.timestamp < 1.0
    }

    /// Puts the library's show back as it was, except what decides which outputs are open and what look is
    /// live: undo never brings a screen back up or changes what the room sees (outputs must
    /// always come down at once).
    private func restoreShow(_ old: ShowConfig) {
        var s = old
        s.lookID = show.lookID
        s.directorLinks = show.directorLinks
        s.control.remotePassword = show.control.remotePassword
        s.control.allowRemoteControl = show.control.allowRemoteControl
        s.control.allowedHosts = show.control.allowedHosts
        for i in s.screens.indices {
            if let now = show.screens.first(where: { $0.id == s.screens[i].id }) {
                s.screens[i].output = now.output
                s.screens[i].enabled = now.enabled
                s.screens[i].lightsShare = now.lightsShare
            } else {
                s.screens[i].output = .none
                s.screens[i].lightsShare = nil
            }
        }
        show = s
        showChanged()
    }

    /// The library as it stands, for a connector call's undo step. Cheap: the arrays share storage until changed.
    struct Snapshot { let show: ShowConfig; let presentations: [Presentation] }
    func snapshot() -> Snapshot { Snapshot(show: show, presentations: presentations) }

    /// Claude's changes, newest last: each connector call that changed the library, with the library as it
    /// was before. Kept apart from the UndoManager, whose run loop grouping folds calls together while the
    /// screens redraw (the run loop never idles), so one undo would take back several of Claude's changes.
    @ObservationIgnored private(set) var connectorUndo: [(snapshot: Snapshot, name: String, at: Date)] = []
    @ObservationIgnored private var lastOperatorStepAt = Date.distantPast

    /// After a connector call: one undo step that puts the library back as it was, if the call changed it.
    func registerConnectorUndo(_ old: Snapshot, name: String) {
        guard Thread.isMainThread, !Store.readOnly else { return }
        let showSame = (try? JSONEncoder().encode(old.show)) == (try? JSONEncoder().encode(show))
        guard !showSame || old.presentations != presentations else { return }
        connectorUndo.append((old, name, Date()))
        if connectorUndo.count > 100 { connectorUndo.removeFirst() }
        logChange(ChangeEntry(who: .ai, name: name, before: old))
    }

    /// The name of what Undo would take back now.
    var nextUndoName: String? {
        if let c = connectorUndo.last, c.at >= lastOperatorStepAt || !undoManager.canUndo { return c.name }
        return undoManager.canUndo ? undoManager.undoActionName : nil
    }

    /// Puts presentations and the show back as in a snapshot, through the same paths as any edit (so what is
    /// live follows by id). The outputs and the live look stay as they are now (see restoreShow).
    /// Puts back the library as it was before one of Claude's changes the operator said no to, and drops that
    /// change's undo step.
    func revertConnectorChange(to old: Snapshot) {
        restore(old)
        if let last = connectorUndo.last, (try? JSONEncoder().encode(last.snapshot.show)) == (try? JSONEncoder().encode(old.show)),
           last.snapshot.presentations == old.presentations {
            connectorUndo.removeLast()
        }
    }

    private func restore(_ old: Snapshot) {
        withoutUndo {
            let oldByID = Dictionary(old.presentations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            for p in presentations where oldByID[p.id] == nil { delete(p.id) }
            for p in old.presentations where presentation(p.id) != p { update(p) }
            restoreShow(old.show)
        }
    }

    /// Puts a backup in place of the library, as one undo step ("Restore backup"). Screens keep
    /// their outputs (restoreShow), so a restore never moves what the room's screens are plugged into.
    func restoreLibrary(_ backup: Snapshot, name: String) {
        let before = snapshot()
        restore(backup)
        connectorUndo.append((before, name, Date()))
        logChange(ChangeEntry(who: .you, name: name, before: before))
    }

    // MARK: Changes

    /// Every change to the library this session, Claude's and the operator's, newest last, each with the
    /// library as it was before it. Edit mode's Changes list shows them and takes back any one of them.
    var changes: [ChangeEntry] = []

    private func logChange(_ e: ChangeEntry) {
        changes.append(e)
        if changes.count > 200 { changes.removeFirst(changes.count - 200) }
    }

    /// What a change touched: the presentations it added, changed or deleted, and the parts of the show.
    private func touched(_ e: ChangeEntry) -> (presentations: Set<UUID>, show: Set<String>, after: Snapshot) {
        let after = changes.first(where: { $0.at > e.at && $0.id != e.id })?.before ?? snapshot()
        let b = Dictionary(e.before.presentations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let a = Dictionary(after.presentations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let ids = Set(b.keys).union(a.keys).filter { b[$0] != a[$0] }
        let bs = ChangeEntry.parts(e.before.show), as_ = ChangeEntry.parts(after.show)
        let keys = Set(bs.keys).union(as_.keys).filter { bs[$0] != as_[$0] }.subtracting(ChangeEntry.untouchable)
        return (ids, keys, after)
    }

    /// Names of things a later change also touched, which taking this one back would take back too.
    func laterChanges(over e: ChangeEntry) -> [String] {
        let t = touched(e)
        let now = snapshot()
        var out: [String] = []
        for id in t.presentations {
            let afterP = t.after.presentations.first { $0.id == id }, nowP = now.presentations.first { $0.id == id }
            if afterP != nowP { out.append(nowP?.name ?? afterP?.name ?? "a presentation") }
        }
        let a = ChangeEntry.parts(t.after.show), n = ChangeEntry.parts(now.show)
        for k in t.show where a[k] != n[k] { out.append(ChangeEntry.partName(k)) }
        return out
    }

    /// Takes back one change, whenever it was made: what it touched goes back to how it was before it, and the
    /// rest of the library stays as it is. Undo (Command-Z) takes the take-back back. Screens keep their outputs
    /// and the live look stays (restoreShow).
    func revert(_ e: ChangeEntry) {
        guard let k = changes.firstIndex(where: { $0.id == e.id }), !changes[k].undone else { return }
        let t = touched(e)
        let before = snapshot()
        withoutUndo {
            for id in t.presentations {
                if let old = e.before.presentations.first(where: { $0.id == id }) { update(old) } else if presentation(id) != nil { delete(id) }
            }
            if !t.show.isEmpty {
                var now: [String: Any] = ChangeEntry.parts(show)
                let was = ChangeEntry.parts(e.before.show)
                for key in t.show { now[key] = was[key] }
                if let data = try? JSONSerialization.data(withJSONObject: now),
                   let s = try? JSONDecoder().decode(ShowConfig.self, from: data) { restoreShow(s) }
            }
        }
        changes[k].undone = true
        connectorUndo.append((before, "Take back " + e.name, Date()))
        logChange(ChangeEntry(who: .you, name: "Took back: " + e.name, before: before))
    }

    /// Edit > Undo and the connector's undo tool: the newest change, Claude's or the operator's.
    func undo() {
        if let c = connectorUndo.last, c.at >= lastOperatorStepAt || !undoManager.canUndo {
            connectorUndo.removeLast()
            restore(c.snapshot)
            return
        }
        if undoManager.canUndo { undoManager.undo() } else { NSSound.beep() }
    }
    func redo() { if undoManager.canRedo { undoManager.redo() } else { NSSound.beep() } }

    private func scheduleSave() {
        guard !Store.readOnly else { return }
        saveTimer?.invalidate()
        saveTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: false) { [weak self] _ in
            self?.saveNow()
        }
    }

    /// The file a presentation is saved in: its name, made safe for Finder ("/" and ":" become "-"),
    /// and " 2", " 3"... when another presentation already has that file. A file that already fits keeps
    /// its number, so names don't shuffle between launches.
    func fileName(for p: Presentation) -> String {
        var base = p.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .controlCharacters).joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasPrefix(".") { base.removeFirst() }
        if base.isEmpty { base = "Untitled" }
        if base.count > 120 { base = String(base.prefix(120)).trimmingCharacters(in: .whitespaces) }
        let taken = Set(fileNames.filter { $0.key != p.id }.map { $0.value.lowercased() })
        func candidate(_ n: Int) -> String { n == 1 ? "\(base).json" : "\(base) \(n).json" }
        if let mine = fileNames[p.id] {
            for n in 1...999 where candidate(n).lowercased() == mine.lowercased() && !taken.contains(mine.lowercased()) { return candidate(n) }
        }
        var n = 1
        while taken.contains(candidate(n).lowercased()) { n += 1 }
        return candidate(n)
    }

    func saveNow() {
        guard !Store.readOnly else { dirty.removeAll(); showDirty = false; return }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        // What fails to write stays dirty, so the next save tries it again.
        var failed = Set<UUID>()
        for id in dirty {
            guard let p = presentation(id) else { continue }     // deleted since
            do {
                let data = try enc.encode(p)
                // Named as in the app. A rename writes the new file, then removes the old one.
                let name = fileName(for: p)
                if let old = fileNames[id], old != name, old.lowercased() == name.lowercased() {
                    // Only the capitals changed: rename the file itself (a write would keep the old spelling).
                    _ = rename(presentationsDir.appendingPathComponent(old).path, presentationsDir.appendingPathComponent(name).path)
                }
                try data.write(to: presentationsDir.appendingPathComponent(name), options: .atomic)
                if let old = fileNames[id], old != name, old.lowercased() != name.lowercased() {
                    try? FileManager.default.removeItem(at: presentationsDir.appendingPathComponent(old))
                }
                fileNames[id] = name
            } catch {
                failed.insert(id)
                report("\(p.name) could not be saved: \(error.localizedDescription)")
            }
        }
        dirty = failed
        if showDirty && !showFileLocked {
            var copy = show
            Self.saveRemotePassword(copy.control.remotePassword)
            UserDefaults.standard.set(copy.control.allowRemoteControl, forKey: "allowRemoteControl")
            UserDefaults.standard.set(copy.control.allowedHosts, forKey: "allowedHosts")
            copy.control.remotePassword = ""
            copy.control.allowRemoteControl = false
            copy.control.allowedHosts = []
            do {
                let data = try enc.encode(copy)
                try data.write(to: showFile, options: .atomic)
                showDirty = false
            } catch {
                report("show.json could not be saved: \(error.localizedDescription)")
            }
        }
    }

    /// show.json was there but could not be read at launch: never saved over this session.
    @ObservationIgnored private(set) var showFileLocked = false
    /// Every save or load problem this session, newest last (also in the activity log).
    @ObservationIgnored private(set) var problems: [String] = []

    private func report(_ s: String) {
        problems.append(s)
        NSLog("CueScreens library: %@", s)
        DispatchQueue.main.async { MainActor.assumeIsolated { Live.shared.log("Library: \(s)") } }
    }

    /// Runs `body` now on the main thread; from another thread, on the main thread next.
    private func onMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread { MainActor.assumeIsolated { body() } }
        else { DispatchQueue.main.async { MainActor.assumeIsolated { body() } } }
    }
}


extension Store {
    /// What a screen shows right now: the current look's setting for it, less the media layer
    /// while a song is live when the look says words only for songs (the Alpha Key: lyrics over the
    /// camera for songs, full screen graphics for everything else).
    @MainActor func liveLook(for screenID: UUID) -> ScreenLook {
        var l = currentLook.look(for: screenID)
        if l.songsWordsOnly, Live.shared.presentation(for: Live.shared.slide)?.kind == .song { l.layers.remove(.media) }
        return l
    }
}

// MARK: The web remote's password

extension Store {
    /// The web remote's password lives in the login keychain, like the API keys. One saved in the app's
    /// preferences by an earlier version moves over on first load.
    static func loadRemotePassword() -> String {
        if let old = UserDefaults.standard.string(forKey: "remotePassword") {
            if !old.isEmpty { Keychain.set(Keychain.webRemote, old) }
            UserDefaults.standard.removeObject(forKey: "remotePassword")
        }
        let p = Keychain.get(Keychain.webRemote) ?? ""
        savedRemotePassword = p
        return p
    }

    /// Writes the keychain only when the password changed, since the library saves often.
    static func saveRemotePassword(_ p: String) {
        guard p != savedRemotePassword else { return }
        Keychain.set(Keychain.webRemote, p)
        savedRemotePassword = p
    }
}

nonisolated(unsafe) private var savedRemotePassword: String?   // touched only from Store, on the main thread
