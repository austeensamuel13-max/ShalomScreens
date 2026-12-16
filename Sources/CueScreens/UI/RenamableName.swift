import SwiftUI

/// A presentation's name that can be renamed in place by double-clicking it. Shows the name; while `editing` it is a text field:
/// Return or clicking away keeps the new name, Esc leaves it as it was, an empty name changes nothing. The
/// presentation's file on disk follows its name, so this renames the file too.
struct RenamableName: View {
    let id: UUID
    let name: String
    var font: Font
    @Binding var editing: Bool
    @State private var draft = ""
    @State private var cancelled = false
    @FocusState private var focused: Bool

    var body: some View {
        if editing {
            TextField("Name", text: $draft)
                .textFieldStyle(.plain).font(font)
                .focused($focused)
                .onSubmit { commit() }
                .onExitCommand { cancelled = true; editing = false }
                .onChange(of: focused) { _, f in if !f, editing, !cancelled { commit() } }
                // Focus a moment later: in the library list the row's own click handling takes the keyboard back
                // first (the field showed, but typing went to the list).
                .onAppear {
                    draft = name; cancelled = false
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(150))
                        focused = true
                    }
                }
        } else {
            Text(name).font(font).lineLimit(1)
        }
    }

    private func commit() {
        editing = false
        RenamableName.rename(id, to: draft)
    }

    /// Renames a presentation; false when nothing changed (empty, the same name, or no such presentation).
    @MainActor @discardableResult
    static func rename(_ id: UUID, to raw: String) -> Bool {
        let n = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !n.isEmpty, UIState.shared.allows(.editLibrary),
              var p = Store.shared.presentation(id), p.name != n else { return false }
        p.name = n
        Store.shared.update(p)
        return true
    }
}
