import SwiftUI
import AppKit

/// A connected display, known by its hardware UUID so two identical
/// monitors never get mixed up and a screen finds its monitor again after
/// it is unplugged and plugged back in.
struct DisplayInfo: Identifiable, Hashable {
    var id: String            // CGDisplay UUID
    var name: String
    var frame: CGRect         // points, global coordinates
    var pixels: CGSize
    var isMain: Bool          // carries the menu bar
    var number: Int           // 1 based, left to right, for Identify

    /// What a screen stores: "uuid|name". The name is only a fallback.
    var target: OutputTarget { .display("\(id)|\(name)") }

    static func all() -> [DisplayInfo] {
        let screens = NSScreen.screens.sorted { $0.frame.minX < $1.frame.minX }
        return screens.enumerated().compactMap { i, s in
            guard let num = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            let uuid = CGDisplayCreateUUIDFromDisplayID(num).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String } ?? "\(num)"
            var px = CGSize(width: s.frame.width * s.backingScaleFactor, height: s.frame.height * s.backingScaleFactor)
            if let mode = CGDisplayCopyDisplayMode(num) { px = CGSize(width: mode.pixelWidth, height: mode.pixelHeight) }
            return DisplayInfo(id: uuid, name: s.localizedName, frame: s.frame, pixels: px,
                               isMain: s == NSScreen.screens.first, number: i + 1)
        }
    }

    static func screen(for d: DisplayInfo) -> NSScreen? {
        NSScreen.screens.first { s in
            guard let num = s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
                  let u = CGDisplayCreateUUIDFromDisplayID(num) else { return false }
            return (CFUUIDCreateString(nil, u.takeRetainedValue()) as String) == d.id
        }
    }

    /// Every display id some screen has saved, kept by `OutputWindows.sync`, so a name
    /// fallback never takes a display another screen owns.
    nonisolated(unsafe) static var savedIDs: Set<String> = []

    /// The connected display a stored target points at: by its hardware id. When
    /// that display is gone, by name only if exactly one connected display has the name and
    /// no other screen saved it by id, so a Stage TV of the same model never takes the Front
    /// Screens picture. A target saved before ids were (a bare name) also needs the name to
    /// be the only one.
    static func find(_ stored: String) -> DisplayInfo? {
        let parts = stored.split(separator: "|", maxSplits: 1).map(String.init)
        let all = all()
        if parts.count == 2, let d = all.first(where: { $0.id == parts[0] }) { return d }
        let name = parts.count == 2 ? parts[1] : stored
        let named = all.filter { $0.name == name }
        guard named.count == 1, let d = named.first, !savedIDs.contains(d.id) else { return nil }
        return d
    }

    /// The id a stored target saved, if it saved one.
    static func savedID(_ stored: String) -> String? {
        let parts = stored.split(separator: "|", maxSplits: 1).map(String.init)
        return parts.count == 2 ? parts[0] : nil
    }

    /// Connected displays the Mac can't tell apart well (the same model, so the same name):
    /// macOS can swap identical displays with no serial number when it starts.
    static func twins() -> [[DisplayInfo]] {
        Dictionary(grouping: all(), by: \.name).values.filter { $0.count > 1 }.map { $0.sorted { $0.number < $1.number } }
    }

    static func name(of stored: String) -> String {
        let parts = stored.split(separator: "|", maxSplits: 1).map(String.init)
        return parts.count == 2 ? parts[1] : stored
    }
}

/// The window that takes a display over: borderless, above the menu bar and
/// the Dock, on every Space, never takes focus, hides the pointer.
final class OutputWindow: NSWindow {
    override init(contentRect: NSRect, styleMask: NSWindow.StyleMask, backing: NSWindow.BackingStoreType, defer flag: Bool) {
        super.init(contentRect: contentRect, styleMask: styleMask, backing: backing, defer: flag)
        isReleasedWhenClosed = false
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Opens an output window on each display a screen is assigned to, a test
/// window for `.window`, and a Blackmagic output for `.decklink`. Nothing is
/// opened for a screen set to `.none`. Call `sync` whenever screens or
/// Outputs change.
@MainActor
final class OutputWindows {
    static let shared = OutputWindows()

    private var windows: [UUID: NSWindow] = [:]
    private var placed: [UUID: String] = [:]
    private var identifyWindows: [NSWindow] = []
    private var delegates: [UUID: TestWindowFullScreen] = [:]
    private var displaySignature = OutputWindows.currentDisplays()

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                // macOS sends this for full screen too (the menu bar and Dock hide on that Space). Re-placing then
                // brought every screen window forward on the desktop and pulled the operator straight back out of
                // full screen, over and over. Only a real display change re-places the outputs.
                let now = OutputWindows.currentDisplays()
                guard now != OutputWindows.shared.displaySignature else { return }
                OutputWindows.shared.displaySignature = now
                OutputWindows.shared.sync(force: true)
            }
        }
    }

    /// The connected displays as they stand: which, where, how many pixels.
    static func currentDisplays() -> [String] {
        DisplayInfo.all().map { "\($0.id) \($0.frame) \($0.pixels)" }
    }

    static var displayNames: [String] { DisplayInfo.all().map(\.name) }

    /// The display the operator window is on.
    static var operatorDisplay: DisplayInfo? {
        guard let main = NSApp.windows.first(where: { $0.title == "Churchfront Screens" && $0.isVisible }),
              let s = main.screen else { return DisplayInfo.all().first { $0.isMain } }
        return DisplayInfo.all().first { DisplayInfo.screen(for: $0) == s }
    }

    var activeCount: Int { windows.count }

    /// How many times `sync` ran, for FullScreenSelfTest.
    static var syncCount = 0

    func sync(force: Bool = false) {
        Self.syncCount += 1
        let store = Store.shared
        DisplayInfo.savedIDs = Set(store.show.screens.compactMap { s in
            if case .display(let stored) = s.output { return DisplayInfo.savedID(stored) }
            return nil
        })
        // The screens engine draws the outputs: this window keeps none of its own.
        if ScreensEngineLink.outputsElsewhere {
            for (_, w) in windows { if w is OutputWindow { NSCursor.unhide() }; w.close() }
            windows = [:]; placed = [:]
            DeckLinkOutputs.shared.sync(screens: [])
            NDIOutputs.shared.sync(screens: [])
            LightsShareOutputs.shared.sync(screens: [])
            return
        }
        let show = Live.shared.showScreens
        var keep = Set<UUID>()
        var claimed = Set<String>()       // one output per display
        for screen in store.show.screens where screen.enabled && show {
            switch screen.output {
            case .display(let stored):
                guard let d = DisplayInfo.find(stored), !claimed.contains(d.id) else { continue }
                claimed.insert(d.id)
                keep.insert(screen.id)
                let key = "display:\(d.id):\(d.frame)"
                if force || placed[screen.id] != key || windows[screen.id] == nil {
                    windows[screen.id]?.close()
                    windows[screen.id] = makeTakeover(screen, on: d)
                    placed[screen.id] = key
                }
            case .window:
                keep.insert(screen.id)
                if placed[screen.id] != "window" || windows[screen.id] == nil {
                    windows[screen.id]?.close()
                    windows[screen.id] = makeTestWindow(screen, front: force)
                    placed[screen.id] = "window"
                } else if let w = windows[screen.id], force || !w.isVisible, !w.styleMask.contains(.fullScreen) {
                    // Closed with its close button: the window is held (isReleasedWhenClosed is false) but ordered
                    // out. Reopen Output Windows (force) brings it back where it was. One in
                    // full screen is already showing, on its own Space: ordering it front again switches Spaces.
                    if w.isMiniaturized { w.deminiaturize(nil) }
                    w.orderFront(nil)
                }
                windows[screen.id]?.title = screen.name
            case .decklink, .decklinkFillKey, .decklinkGroup, .ndi, .none:
                break
            }
        }
        for (id, w) in windows where !keep.contains(id) {
            if w is OutputWindow { NSCursor.unhide() }
            w.close()
            windows[id] = nil
            placed[id] = nil
            delegates[id] = nil
        }
        DeckLinkOutputs.shared.sync(screens: show ? store.show.screens.filter(\.enabled) : [])
        NDIOutputs.shared.sync(screens: show ? store.show.screens.filter(\.enabled) : [])
        // CueLights on this Mac sees the picture whether or not the outputs are on (with outputs off to
        // keep the laptop's screen free, CueLights' room view lost CueScreens's picture).
        LightsShareOutputs.shared.sync(screens: store.show.screens.filter(\.enabled))
    }

    private func makeTakeover(_ screen: ScreenConfig, on d: DisplayInfo) -> NSWindow? {
        guard let ns = DisplayInfo.screen(for: d) else { return nil }
        let host = NSHostingView(rootView: ShapedScreen(screenID: screen.id)
            .ignoresSafeArea()
            .onHover { inside in if inside { NSCursor.hide() } else { NSCursor.unhide() } })
        host.sizingOptions = []                      // the display sets the size, never the picture
        let w = OutputWindow(contentRect: ns.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: ns)
        w.contentView = host
        w.backgroundColor = .black
        w.isOpaque = true
        w.hasShadow = false
        w.level = .screenSaver                        // above the menu bar and the Dock
        w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        w.isReleasedWhenClosed = false
        w.hidesOnDeactivate = false
        w.title = screen.name
        w.setFrame(ns.frame, display: true)
        w.orderFrontRegardless()
        return w
    }

    private func makeTestWindow(_ screen: ScreenConfig, front: Bool = false) -> NSWindow {
        let host = NSHostingView(rootView: ShapedScreen(screenID: screen.id).ignoresSafeArea())
        host.sizingOptions = []                      // the picture never sizes the window
        let aspect = CGFloat(screen.width) / CGFloat(max(1, screen.height))
        let w = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 640, height: 640 / aspect),
                         styleMask: [.titled, .resizable, .closable, .miniaturizable], backing: .buffered, defer: false)
        w.contentView = host
        w.contentAspectRatio = NSSize(width: aspect, height: 1)
        w.collectionBehavior.insert(.fullScreenPrimary)
        let fs = TestWindowFullScreen(aspect: aspect)
        w.delegate = fs
        delegates[screen.id] = fs
        w.backgroundColor = .black
        w.isReleasedWhenClosed = false
        w.title = screen.name
        w.setFrameAutosaveName("Output-\(screen.id.uuidString)")
        // A saved frame from before the aspect lock can be any shape, which letterboxes the picture: keep the
        // saved width and position and fit the height to the screen's shape.
        let content = w.contentRect(forFrameRect: w.frame)
        let fitted = content.width / aspect
        if abs(fitted - content.height) > 1 {
            var r = content; r.origin.y += content.height - fitted; r.size.height = fitted
            w.setFrame(w.frameRect(forContentRect: r), display: false)
        }
        // On a one-display Mac the operator window stays on top when the app opens, so the playlist and previews
        // are never hidden under the outputs. Reopen Output Windows brings them to the front.
        if !front, let main = NSApp.windows.first(where: { $0.title == "Churchfront Screens" && $0.isVisible }) {
            w.order(.below, relativeTo: main.windowNumber)
        } else {
            w.orderFront(nil)
        }
        return w
    }

    // MARK: Identify

    /// Shows each display's number and name, and the screen assigned to it,
    /// for three seconds.
    func identify() {
        identifyWindows.forEach { $0.close() }
        identifyWindows = []
        let screens = Store.shared.show.screens
        for d in DisplayInfo.all() {
            guard let ns = DisplayInfo.screen(for: d) else { continue }
            let assigned = screens.filter { if case .display(let s) = $0.output { return DisplayInfo.find(s)?.id == d.id }; return false }
            let w = OutputWindow(contentRect: ns.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: ns)
            w.isReleasedWhenClosed = false          // the array owns it; closing must not free it too
            w.isOpaque = false
            w.backgroundColor = .clear
            w.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
            w.ignoresMouseEvents = true
            w.collectionBehavior = [.canJoinAllSpaces, .stationary]
            w.contentView = NSHostingView(rootView: IdentifyCard(number: d.number, name: d.name,
                                                                  role: assigned.map(\.name).joined(separator: ", "),
                                                                  isOperator: d.id == Self.operatorDisplay?.id))
            w.setFrame(ns.frame, display: true)
            w.orderFrontRegardless()
            identifyWindows.append(w)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            MainActor.assumeIsolated {
                OutputWindows.shared.identifyWindows.forEach { $0.close() }
                OutputWindows.shared.identifyWindows = []
            }
        }
    }
}

/// A screen window in macOS full screen: its 16:9 lock comes off so it fills the display (the picture
/// covers or fits it as any screen of that shape), and goes back on when it leaves full screen.
@MainActor
final class TestWindowFullScreen: NSObject, NSWindowDelegate {
    let aspect: CGFloat
    init(aspect: CGFloat) { self.aspect = aspect }

    func windowWillEnterFullScreen(_ n: Notification) {
        // The aspect ratio and resize increments cancel each other: increments of one point lift the lock.
        (n.object as? NSWindow)?.contentResizeIncrements = NSSize(width: 1, height: 1)
    }
    func windowDidExitFullScreen(_ n: Notification) {
        (n.object as? NSWindow)?.contentAspectRatio = NSSize(width: aspect, height: 1)
    }
    func window(_ window: NSWindow, willUseFullScreenContentSize proposed: NSSize) -> NSSize { proposed }
}

struct IdentifyCard: View {
    var number: Int
    var name: String
    var role: String
    var isOperator: Bool
    var body: some View {
        VStack(spacing: 10) {
            Text("\(number)").font(Signal.sans(160, .bold)).foregroundStyle(Signal.accent)
            Text(name).font(Signal.heading).foregroundStyle(Signal.ink)
            Text(role.isEmpty ? (isOperator ? "Operator screen" : "Not used") : role.uppercased())
                .font(Signal.sans(14, .bold)).tracking(14 * 0.14)
                .foregroundStyle(role.isEmpty ? Signal.inkSubtle : Signal.success)
        }
        .padding(48)
        .background(RoundedRectangle(cornerRadius: Signal.rLG).fill(Signal.bg.opacity(0.92)))
        .overlay(RoundedRectangle(cornerRadius: Signal.rLG).stroke(Signal.line))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What can go wrong between screens and displays, for the toolbar's Screens button and
/// Screen Setup.
@MainActor
enum DisplayCheck {
    /// Screens set to a display that isn't connected.
    static var missing: [ScreenConfig] {
        Store.shared.show.screens.filter { s in
            guard s.enabled, case .display(let stored) = s.output else { return false }
            return DisplayInfo.find(stored) == nil
        }
    }

    /// Pairs of identical displays that both carry a screen: these can swap at startup.
    static var swappable: [(DisplayInfo, ScreenConfig, DisplayInfo, ScreenConfig)] {
        var out: [(DisplayInfo, ScreenConfig, DisplayInfo, ScreenConfig)] = []
        let screens = Store.shared.show.screens.filter(\.enabled)
        func on(_ d: DisplayInfo) -> ScreenConfig? {
            screens.first { if case .display(let st) = $0.output { return DisplayInfo.find(st)?.id == d.id }; return false }
        }
        for group in DisplayInfo.twins() {
            let used = group.compactMap { d in on(d).map { (d, $0) } }
            for i in used.indices { for j in used.indices where j > i { out.append((used[i].0, used[i].1, used[j].0, used[j].1)) } }
        }
        return out
    }

    /// Swaps two screens' displays, for identical displays that came up the wrong way round.
    static func swap(_ a: UUID, _ b: UUID) {
        Store.shared.editShow { s in
            guard let i = s.screens.firstIndex(where: { $0.id == a }), let j = s.screens.firstIndex(where: { $0.id == b }) else { return }
            let o = s.screens[i].output
            s.screens[i].output = s.screens[j].output
            s.screens[j].output = o
        }
        OutputWindows.shared.sync(force: true)
        Live.shared.log("Swapped the displays of \(Store.shared.show.screens.first { $0.id == a }?.name ?? "") and \(Store.shared.show.screens.first { $0.id == b }?.name ?? "")")
    }

    static var needsLook: Bool { !missing.isEmpty || !swappable.isEmpty }
}
