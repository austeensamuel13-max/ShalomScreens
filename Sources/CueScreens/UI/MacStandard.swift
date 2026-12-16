import AppKit
import SwiftUI

// The Mac's own habits, in every window, so the usual Mac shortcuts and commands work: a title bar that zooms on a double click, and an Edit menu whose Undo, Cut, Copy, Paste,
// Delete, Select All and Find reach whatever the operator is working in.

// MARK: Title bar

/// The operator window hides its title bar, so the toolbar stands in for it: drag it to move the window, double
/// click it to zoom (or minimize, or nothing, as System Settings, Desktop and Dock, "Double-click a window's title
/// bar to" says). Put it behind the toolbar's controls; they keep their own clicks.
struct TitleBarArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { TitleBarView() }
    func updateNSView(_ view: NSView, context: Context) {}

    final class TitleBarView: NSView {
        override var mouseDownCanMoveWindow: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with e: NSEvent) {
            guard let w = window else { return }
            if e.clickCount == 2 { TitleBarArea.doubleClick(w) } else { w.performDrag(with: e) }
        }
    }

    @MainActor static func doubleClick(_ w: NSWindow) {
        let global = UserDefaults(suiteName: UserDefaults.globalDomain)
        let action = global?.string(forKey: "AppleActionOnDoubleClick")
            ?? (global?.bool(forKey: "AppleMiniaturizeOnDoubleClick") == true ? "Minimize" : "Maximize")
        switch action {
        case "Minimize": w.miniaturize(nil)
        case "None", "Do Nothing": break
        case "Fill":
            if let screen = w.screen { w.setFrame(screen.visibleFrame, display: true, animate: true) }
        default: w.zoom(nil)
        }
    }
}

// MARK: Edit menu

/// The slide editor's own undo and select all, set while it is open so the Edit menu reaches them.
@MainActor
final class EditorHooks {
    static let shared = EditorHooks()
    var undo: (() -> Void)?
    var redo: (() -> Void)?
    var selectAll: (() -> Void)?
    var duplicate: (() -> Void)?
    func clear() { undo = nil; redo = nil; selectAll = nil; duplicate = nil }
}

@MainActor
enum StandardEdit {
    /// The text box being typed in, in the window in front.
    static var textResponder: NSTextView? { NSApp.keyWindow?.firstResponder as? NSTextView }

    static var operatorWindowIsKey: Bool {
        guard let w = NSApp.keyWindow else { return false }
        return w.title == "Shalom Screens" || w.identifier?.rawValue.hasPrefix("main") == true
    }

    /// Undo goes to the text box being typed in when it has something to undo, then to the slide editor when it
    /// is open in the operator window, then to the library.
    static func undo() {
        if let t = textResponder, t.undoManager?.canUndo == true { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil); return }
        if operatorWindowIsKey, UIState.shared.editing, let u = EditorHooks.shared.undo { u(); return }
        Store.shared.undo()
    }

    static func redo() {
        if let t = textResponder, t.undoManager?.canRedo == true { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil); return }
        if operatorWindowIsKey, UIState.shared.editing, let r = EditorHooks.shared.redo { r(); return }
        Store.shared.redo()
    }

    /// Cut, Copy, Paste, Duplicate and Delete: the slide grid's slides when nothing is being typed in the operator
    /// window, otherwise the usual way through whatever has focus (a text box, the slide editor's canvas).
    static func perform(_ selector: String, slide key: String) {
        if textResponder == nil, operatorWindowIsKey, KeyControl.shared.slideCommand(key, in: NSApp.keyWindow) { return }
        if key == "d", textResponder == nil, operatorWindowIsKey, UIState.shared.editing, let d = EditorHooks.shared.duplicate { d(); return }
        if !NSApp.sendAction(Selector((selector)), to: nil, from: nil), key == "d" || key == "delete" { NSSound.beep() }
    }

    static func selectAll() {
        if textResponder == nil, operatorWindowIsKey, UIState.shared.editing, let s = EditorHooks.shared.selectAll { s(); return }
        NSApp.sendAction(#selector(NSResponder.selectAll(_:)), to: nil, from: nil)
    }

    /// Find: the library's search box, in the operator window.
    static func find() {
        let ui = UIState.shared
        guard ui.shows(UIState.SidebarMode.library.gate) else { NSSound.beep(); return }
        NSApp.windows.first { $0.title == "Shalom Screens" }?.makeKeyAndOrderFront(nil)
        ui.sidebar = .library
        ui.focusSearch += 1
    }
}

struct EditCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { StandardEdit.undo() }.keyboardShortcut("z")
            Button("Redo") { StandardEdit.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) {
            Button("Cut") { StandardEdit.perform("cut:", slide: "x") }.keyboardShortcut("x")
            Button("Copy") { StandardEdit.perform("copy:", slide: "c") }.keyboardShortcut("c")
            Button("Paste") { StandardEdit.perform("paste:", slide: "v") }.keyboardShortcut("v")
            Button("Paste and Match Style") { NSApp.sendAction(#selector(NSTextView.pasteAsPlainText(_:)), to: nil, from: nil) }
                .keyboardShortcut("v", modifiers: [.command, .option, .shift])
            Button("Duplicate") { StandardEdit.perform("duplicate:", slide: "d") }.keyboardShortcut("d")
            Button("Delete") { StandardEdit.perform("delete:", slide: "delete") }
            Button("Select All") { StandardEdit.selectAll() }.keyboardShortcut("a")
        }
        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Find in Library") { StandardEdit.find() }.keyboardShortcut("f")
        }
    }
}
