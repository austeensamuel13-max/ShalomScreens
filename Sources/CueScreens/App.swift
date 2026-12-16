import SwiftUI
import AppKit

/// One executable, three jobs: the app; `--screens-engine`, which draws the outputs;
/// and `--screens-guard`, which keeps the engine running.
@main
enum Launch {
    static func main() {
        let args = CommandLine.arguments
        if args.contains("--screens-guard") { runScreensGuard() }
        if args.contains("--screens-engine") { ScreensEngine.run() }
        CueScreensApp.main()
    }
}

struct CueScreensApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    init() { Migration.runOnce() }

    var body: some Scene {
        Window("Shalom Screens", id: "main") {
            MainView()
                .connectorConfirmations()   // claude asks before deleting
                .preferredColorScheme(.dark)
                .frame(minWidth: 1180, minHeight: 720)
        }
        .defaultSize(width: 1680, height: 930)
        .windowStyle(.hiddenTitleBar)
        .commands { CueScreensCommands(); EditCommands() }

        Window("Screen Setup", id: "screens") {
            ScreenSetupView()
                .preferredColorScheme(.dark)
                .frame(minWidth: 860, minHeight: 640)
        }
        .defaultSize(width: 1040, height: 820)

        // Looks, Themes and Stage, side by side in their own window.
        Window("Looks, Themes and Stage", id: "design") {
            DesignView()
                .preferredColorScheme(.dark)
                .frame(minWidth: 980, minHeight: 620)
        }
        .defaultSize(width: 1320, height: 860)

        // Help > CueScreens Help (the item only said help isn't available).
        Window("Shalom Screens Help", id: "help") {
            HelpView().preferredColorScheme(.dark)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .preferredColorScheme(.dark)
                .frame(minWidth: 1120, idealWidth: 1220, minHeight: 640, idealHeight: 840)   // room for the sidebar and a screen card
        }
        .windowResizability(.contentMinSize)     // the stage editor and mappings want room
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.regular)
        MainActor.assumeIsolated {
            _ = Store.shared
            ScreensEngineLink.shared.start()        // before the outputs: the engine draws them
            OutputWindows.shared.sync()
            AudioOutput.shared.start()              // the sound on the chosen output (Dante Virtual Soundcard)
            AppLaunch.startServices()
            KeyControl.shared.install()
            Watchdog.shared.start()
            if !ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("CUESCREENS_") && $0.hasSuffix("TEST") }) {
                Backups.shared.start()               // slides and settings, daily
                let gone = MediaCheck.missing().count
                if gone > 0 { Live.shared.log("Media: \(gone) file\(gone == 1 ? " is" : "s are") missing. Settings, Library and Backups.") }
            }
            #if DEBUG
            // Development self-tests (Sources/CueScreens/SelfTests), each run only when its CUESCREENS_*TEST variable is set.
            ToolSelfTest.runIfAsked()
            EngineSelfTest.runIfAsked()
            ToolSelfTest.editorTestIfAsked()
            ToolSelfTest.viewTestIfAsked()
            ToolSelfTest.clipTestIfAsked()
            ToolSelfTest.cueStackTestIfAsked()
            FullScreenSelfTest.runIfAsked()
            ToolSelfTest.meterTestIfAsked()
            BugfixSelfTest.runIfAsked()
            MacKeysSelfTest.runIfAsked()
            BuildsSelfTest.runIfAsked()
            LibrarySelfTest.runIfAsked()
            BundleSelfTest.runIfAsked()
            MerlinSelfTest.runIfAsked()
            #endif
        }
        // Test copies stay in the background, behind the operator's work.
        if !ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("CUESCREENS_") && $0.hasSuffix("TEST") }) {
            NSApp.activate(ignoringOtherApps: true)
        }
        DispatchQueue.main.async { MainActor.assumeIsolated { WindowSize.fitOnFirstLaunch() } }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }

    /// Asked every time CueScreens quits, as CueStack does: Cancel is
    /// the default, so a stray Return keeps the screens up. It says what goes
    /// dark when something is showing. Test runs quit without asking.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if ProcessInfo.processInfo.environment.keys.contains(where: { $0.hasPrefix("CUESCREENS_") && $0.hasSuffix("TEST") }) {
            return .terminateNow
        }
        if ScreensEngineLink.relaunching { return .terminateNow }     // Relaunch: the screens hold
        return MainActor.assumeIsolated {
            let live = Live.shared
            var showing: [String] = []
            if live.slide != nil { showing.append("slides") }
            if live.announcement != nil { showing.append("announcements") }
            if live.media != nil { showing.append("media") }
            if live.audio != nil { showing.append("music") }
            if !live.props.isEmpty { showing.append("overlays") }
            if live.message != nil { showing.append("a message") }
            let a = NSAlert()
            a.messageText = "Quit Shalom Screens?"
            a.informativeText = showing.isEmpty
                ? "Your library is saved."
                : "The screens are showing \(ListFormatter.localizedString(byJoining: showing)), and they'll go dark. Your library is saved."
            let cancel = a.addButton(withTitle: "Cancel")
            let quit = a.addButton(withTitle: "Quit")
            cancel.keyEquivalent = "\r"
            quit.keyEquivalent = ""
            // Quit is drawn as the destructive choice, never the blue default, so Return keeps the screens up
            // (Quit showed as the default).
            quit.hasDestructiveAction = true
            a.window.defaultButtonCell = cancel.cell as? NSButtonCell
            cancel.setAccessibilityLabel("Cancel")
            quit.setAccessibilityLabel("Quit Shalom Screens")
            NSApp.activate(ignoringOtherApps: true)
            return a.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
        }
    }

    func applicationWillTerminate(_ note: Notification) {
        Store.shared.saveNow()
        LibraryLock.release()                       // the next Mac opens it without a warning
        // Quit stops the screens engine too; Relaunch leaves it holding the screens.
        MainActor.assumeIsolated { ScreensEngineLink.shared.quitAll() }
        MainActor.assumeIsolated { DeckLinkOutputs.shared.closeAll(); LightsShareOutputs.shared.closeAll() }
        // The connector's bridge file goes with the app, so helpers never dial a dead port.
        MainActor.assumeIsolated { MCPBridge.shared.stop() }
    }
}

/// The first time the app opens, the operator window fills the usable area of
/// its screen (not macOS full screen, which would hide the menu bar and move
/// the app to its own Space). After that, macOS restores whatever size the
/// operator left it at.
@MainActor
enum WindowSize {
    static func fitOnFirstLaunch() {
        let key = "fittedToScreen"
        guard !UserDefaults.standard.bool(forKey: key) || ProcessInfo.processInfo.environment["CUESCREENS_FIT"] != nil,
              let w = NSApp.windows.first(where: { $0.title == "Shalom Screens" }),
              let screen = w.screen ?? NSScreen.main else { return }
        w.setFrame(screen.visibleFrame, display: true, animate: false)
        UserDefaults.standard.set(true, forKey: key)
    }
}

/// Keys the operator uses without reaching for the mouse. Ignored while a
/// text field has focus.
@MainActor
final class KeyControl {
    static let shared = KeyControl()
    private var monitor: Any?

    func install() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { KeyControl.shared.handle(event) ? nil : event }
        }
    }

    static let arrows: Set<UInt16> = [123, 124, 125, 126, 116, 121]               // arrows, page up, page down

    func handle(_ e: NSEvent) -> Bool {
        // The clear keys work whatever has focus and whichever window is in front:
        // they are how an operator takes the screens down in a hurry.
        if !e.modifierFlags.contains(.command), let clear = Self.clearKeys[e.keyCode] {
            Live.shared.perform(clear, source: "key")
            return true
        }
        // While a presentation is open for editing, keys belong to the editor, never to live output.
        if UIState.shared.editing { return false }
        if e.modifierFlags.contains(.command) { return slideClipboard(e) }
        // In a text box: typing goes to the box. Only an empty box gives up
        // the arrow keys, so a cursor left in a search box doesn't stop them
        // moving the slides.
        if let t = e.window?.firstResponder as? NSTextView {
            guard Self.arrows.contains(e.keyCode), t.string.isEmpty else { return false }
        } else if let r = e.window?.firstResponder, r is NSText {
            return false
        }
        // Only the operator window drives slides, not Settings or a sheet.
        guard e.window?.title == "Shalom Screens" || e.window?.identifier?.rawValue.hasPrefix("main") == true else { return false }
        let live = Live.shared
        if [51, 117].contains(e.keyCode), e.modifierFlags.intersection([.shift, .option, .control]).isEmpty {
            return slideCommand("delete", in: e.window)                                 // Delete, Forward Delete
        }
        switch e.keyCode {
        case 124, 125, 49, 121: next(); return true                                   // right, down, space, page down
        case 123, 126, 116: live.perform(.previous, source: "key"); return true      // left, up, page up
        default: break
        }
        // In Show mode the number keys run the macros, in the order the operator panel numbers them.
        if UIState.shared.showMode, e.modifierFlags.intersection([.shift, .option, .control]).isEmpty,
           let ch = e.charactersIgnoringModifiers, ch.count == 1, let d = Int(ch),
           let m = OperatorPanel.macroForKey(d == 0 ? 10 : d, in: Store.shared.show) {
            live.perform(.macro(m.id), source: "key")
            return true
        }
        // A letter jumps to the group that starts with it: C chorus, V verse, B bridge.
        if let ch = e.charactersIgnoringModifiers?.lowercased(), ch.count == 1,
           let group = Self.hotkeys[ch] {
            live.perform(.triggerGroup(name: group), source: "key")
            return true
        }
        return false
    }

    /// Next, from the keyboard: the presentation that is open.
    /// When another one is live, Next starts the open one at
    /// its first slide instead of stepping the live one.
    private func next() {
        let live = Live.shared, ui = UIState.shared, store = Store.shared
        if let id = ui.presentationID, live.slide?.presentationID != id, live.slide != nil,
           let p = store.presentation(id), p.kind != .announcement,
           let first = p.ordered().first(where: { $0.slide.enabled })?.index {
            if let pl = ui.playlistID, let item = live.itemIndex(of: id, in: pl, near: ui.itemIndex) {
                live.perform(.triggerPlaylistItem(playlist: pl, item: item, slide: first), source: "key")
            } else {
                live.perform(.triggerSlide(presentation: id, index: first), source: "key")
            }
            return
        }
        live.perform(.next, source: "key")
    }

    /// Command-C, Command-X, Command-V and Command-D on the slide grid, outside the editor.
    /// Text boxes keep their own copy and paste: only when nothing is typing.
    private func slideClipboard(_ e: NSEvent) -> Bool {
        let mods = e.modifierFlags.intersection([.command, .shift, .option, .control])
        guard mods == .command, let key = e.charactersIgnoringModifiers?.lowercased(), ["c", "x", "v", "d"].contains(key) else { return false }
        if let r = e.window?.firstResponder, r is NSText { return false }
        return slideCommand(key, in: e.window)
    }

    /// A slide grid command, from a key or the Edit menu: "c" copy, "x" cut, "v" paste, "d" duplicate, "delete".
    /// False when the slide grid isn't what the operator is working in, so the command goes on to whatever is.
    func slideCommand(_ key: String, in window: NSWindow?) -> Bool {
        guard window?.title == "Shalom Screens" || window?.identifier?.rawValue.hasPrefix("main") == true else { return false }
        let ui = UIState.shared
        guard !ui.editing, let pid = ui.presentationID, let p = Store.shared.presentation(pid) else { return false }
        // The selection only counts while it is still in the open presentation.
        let selected = ui.selectedSlideID.flatMap { SlideClipboard.locate($0, in: p) != nil ? $0 : nil }
        if key != "c", !ui.allows(.editSlides) { return true }   // swallowed, with the beep
        switch key {
        case "c":
            guard let id = selected else { return false }
            return SlideClipboard.copy([id], from: pid)
        case "x", "delete":
            // Edit > Undo puts it back, so Delete needs no question.
            guard let id = selected, let at = SlideClipboard.locate(id, in: p) else { return false }
            if key == "x" { guard SlideClipboard.copy([id], from: pid) else { return false } }
            SlideClipboard.delete(id, in: pid)
            let slides = Store.shared.presentation(pid)?.groups[safe: at.group]?.slides ?? []
            ui.selectedSlideID = slides[safe: min(at.slide, slides.count - 1)]?.id
            return true
        case "v":
            let ids = SlideClipboard.paste(into: pid, after: selected)
            if let last = ids.last { ui.selectedSlideID = last }
            return !ids.isEmpty
        default:
            guard let id = selected, let copy = SlideClipboard.duplicate(id, in: pid) else { return false }
            ui.selectedSlideID = copy
            return true
        }
    }

    /// F1 to F6, handled before anything else in `handle`.
    static let clearKeys: [UInt16: Action] = [
        122: .clearAll,             // F1
        120: .clear(.slide),        // F2
        99: .clear(.media),         // F3
        118: .clear(.props),        // F4
        96: .clear(.messages),      // F5
        97: .clearToLogo,           // F6
    ]

    static let hotkeys = ["c": "Chorus", "v": "Verse", "b": "Bridge", "p": "Pre-Chorus", "t": "Tag", "e": "Ending", "i": "Intro"]
}

struct CueScreensCommands: Commands {
    @Environment(\.openWindow) private var openWindow
    var body: some Commands {
        // Command-W closes the window in front, but never the operator window: closing it left volunteers with
        // only black output windows. Window > CueScreens still brings it back if it goes.
        CommandGroup(replacing: .saveItem) {
            Button("Close Window") {
                guard let w = NSApp.keyWindow else { return }
                if w.title == "Shalom Screens" || w.identifier?.rawValue.hasPrefix("main") == true { NSSound.beep(); return }
                w.performClose(nil)
            }
            .keyboardShortcut("w")
            Divider()
            Button("Save") { Store.shared.saveNow() }       // the library saves itself; this saves now
                .keyboardShortcut("s")
        }
        CommandGroup(replacing: .help) {
            Button("Shalom Screens Help") { openWindow(id: "help") }
                .keyboardShortcut("?", modifiers: [.command])
        }
        CommandGroup(replacing: .appTermination) {
            Button("Relaunch Shalom Screens") { ScreensEngineLink.relaunch() }
                .keyboardShortcut("q", modifiers: [.command, .option])
            Button("Quit Shalom Screens") { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
        CommandGroup(replacing: .newItem) {
            Button("New Playlist") { NewItems.playlist() }
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("New Message") { NewItems.presentation(.message) }
            Button("New Announcement") { NewItems.presentation(.announcement) }
            Button("New Presentation") { NewItems.presentation(.other) }
        }
        CommandGroup(after: .newItem) {
            Button("New Song from Lyrics...") { if UIState.shared.allows(.editLibrary) { UIState.shared.showLyricPaste = true } }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Import...") { if UIState.shared.allows(.editLibrary) { UIState.shared.showImport = true } }
                .keyboardShortcut("i", modifiers: [.command])
            Button("Adjust Timing...") { UIState.shared.showTiming = true }
                .keyboardShortcut("t", modifiers: [.command, .option])
                .disabled(UIState.shared.presentationID == nil)
            Button("Bible...") { if UIState.shared.allows(.editLibrary) { UIState.shared.showBible = true } }
                .keyboardShortcut("b", modifiers: [.command, .shift])
        }
        CommandGroup(after: .sidebar) {
            ShowModeMenuItem()
            Button("Customize Show Mode...") { UIState.shared.customizeShowMode() }
            Button("Looks, Themes and Stage...") { DesignWindow.open() }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button(UIState.shared.monitorsOff ? "Show Program and Next" : "Hide Program and Next") { UIState.shared.monitorsOff.toggle() }
                .keyboardShortcut("p", modifiers: [.command, .option])
            Button(UIState.shared.playlistBinOpen ? "Hide Playlists" : "Show Playlists") { UIState.shared.playlistBinOpen.toggle() }
                .keyboardShortcut("0", modifiers: [.command, .option])
            Button(UIState.shared.serviceOff ? "Show Service" : "Hide Service") { UIState.shared.serviceOff.toggle() }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Media Browser") { UIState.shared.toggleBrowser(.media) }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Button("Audio Browser") { UIState.shared.toggleBrowser(.audio) }
                .keyboardShortcut("3", modifiers: [.command, .option])
            Divider()
        }
        CommandMenu("Screens") {
            Button("Show or Hide Screens") {
                Live.shared.showScreens.toggle()
                OutputWindows.shared.sync()
            }
            .keyboardShortcut("1", modifiers: [.command])
            Button("Reopen Output Windows") { OutputWindows.shared.sync(force: true) }
            Button("Identify Displays") { OutputWindows.shared.identify() }
        }
        CommandMenu("Live") {
            // The slide keys are the arrows, Space and Page Down; listed here so they can be found.
            Button("Next Slide (Right Arrow or Space)") { Live.shared.perform(.next, source: "menu") }
            Button("Previous Slide (Left Arrow)") { Live.shared.perform(.previous, source: "menu") }
            Divider()
            Button("Next Item") { Live.shared.perform(.nextItem) }.keyboardShortcut(.downArrow, modifiers: [.command])
            Button("Previous Item") { Live.shared.perform(.previousItem) }.keyboardShortcut(.upArrow, modifiers: [.command])
            Divider()
            Button("Clear All") { Live.shared.perform(.clearAll) }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])     // F1 too, from anywhere
            Button("Clear to Logo") { Live.shared.perform(.clearToLogo) }
        }
    }
}

/// Starts the control servers. Kept apart so the control layer can grow
/// without touching the app shell.
@MainActor
enum AppLaunch {
    static func startServices() {
        // The engine test is a second copy of the app: no ports, no connector. So are the library
        // test and CUESCREENS_GUITEST, a copy to drive by hand beside the operator's own.
        let env = ProcessInfo.processInfo.environment
        guard env["CUESCREENS_ENGINETEST"] == nil, env["CUESCREENS_MACKEYSTEST"] == nil, env["CUESCREENS_BUILDSTEST"] == nil,
              env["CUESCREENS_LIBRARYTEST"] == nil, env["CUESCREENS_GUITEST"] == nil,
              env["CUESCREENS_BUNDLETEST"] == nil,
              env["CUESCREENS_FULLSCREENTEST"] == nil else { return }
        ControlServicesHook.start()
        MCPBridge.shared.start()
    }
}

/// View > Switch to Show Mode / Switch to Edit Mode, as in CueStack.
struct ShowModeMenuItem: View {
    var ui = UIState.shared
    var body: some View {
        // The four modes, Control-Command-1 to 4 (Command-1 is Show or Hide Screens). Command-M still flips Show and Edit.
        ForEach(UIState.Mode.visible) { m in
            Button(m.rawValue) { ui.mode = m }
                .keyboardShortcut(KeyEquivalent(Character(String(m.number))), modifiers: [.command, .control])
        }
        Button(ui.showMode ? "Switch to Edit" : "Switch to Show") {
            Live.shared.perform(.showMode(!ui.showMode), source: "menu")
        }
        .keyboardShortcut("m")
    }
}

/// Help > CueScreens Help: the keys an operator uses and where to ask.
struct HelpView: View {
    private let keys: [(String, String)] = [
        ("Right Arrow, Down Arrow, Space", "Next slide"),
        ("Left Arrow, Up Arrow", "Previous slide"),
        ("Command Down Arrow, Command Up Arrow", "Next or previous playlist item"),
        ("C, V, B, P, T, E, I", "Chorus, Verse, Bridge, Pre-Chorus, Tag, Ending, Intro"),
        ("F1", "Clear all"),
        ("F2 to F5", "Clear slide, media, overlays, messages"),
        ("F6", "Clear to logo (choose the logo in Settings, General)"),
        ("Command 1", "Hide or show every output"),
        ("Command Z, Shift Command Z", "Undo and redo: in a text box, the slide editor, or the library (a deleted song, a playlist change)"),
        ("Command C, X, V, D", "Copy, cut, paste or duplicate the selected slide"),
        ("Delete", "Delete the selected slide (Command Z brings it back)"),
        ("Command F", "Search the library"),
        ("Double click the top bar", "Zoom the window, as System Settings, Desktop and Dock says"),
        ("Command M", "Switch between Show mode and Edit mode"),
        ("Command Comma", "Settings"),
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Shalom Screens Help").font(Signal.sans(20, .bold))
            Text("Ask Claude to do it for you: add Shalom Screens to the Claude app (Settings, Connections, Add to Claude), then ask it to build a Sunday, fix a slide or change a look.")
                .font(Signal.sans(13)).fixedSize(horizontal: false, vertical: true)
            Text("Keys").font(Signal.sans(13, .semibold)).foregroundStyle(Signal.inkMuted)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                ForEach(keys, id: \.0) { k in
                    GridRow {
                        Text(k.0).font(Signal.mono(12))
                        Text(k.1).font(Signal.sans(12))
                    }
                }
            }
            Text("Closed an output window? Screens, Reopen Output Windows brings it back. Closed the operator window? Window, Shalom Screens brings it back.")
                .font(Signal.sans(12)).foregroundStyle(Signal.inkMuted).fixedSize(horizontal: false, vertical: true)
            Link("Churchfront support: churchfront.com", destination: URL(string: "https://churchfront.com")!)
                .font(Signal.sans(13, .semibold))
        }
        .padding(24)
        .frame(width: 560)
    }
}
