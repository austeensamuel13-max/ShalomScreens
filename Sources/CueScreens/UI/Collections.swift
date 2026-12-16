import SwiftUI

/// Picks which collection of macros or overlays a panel shows, and
/// makes, renames and deletes them.
struct CollectionBar: View {
    var noun: String                                     // "macros", "overlays"
    var path: WritableKeyPath<ShowConfig, [ItemCollection]>
    @Binding var selected: UUID?
    var store = Store.shared
    @State private var naming: NameRequest?

    private struct NameRequest: Identifiable { let id = UUID(); var collection: UUID?; var text: String }

    private var collections: [ItemCollection] { store.show[keyPath: path] }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("All \(noun)") { selected = nil }
                if !collections.isEmpty { Divider() }
                ForEach(Array(collections.enumerated()), id: \.element.id) { i, c in
                    Button("\(i + 1)  \(c.name)") { selected = c.id }
                }
                Divider()
                Button("New collection…") { naming = NameRequest(collection: nil, text: "") }
                if let c = current {
                    Button("Rename \(c.name)…") { naming = NameRequest(collection: c.id, text: c.name) }
                    Button("Delete \(c.name)", role: .destructive) {
                        store.editShow { $0[keyPath: path].removeAll { $0.id == c.id } }
                        selected = nil
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Caps("Collection")
                    Text(current.map { "\(number($0)) · \($0.name)" } ?? "All \(noun)").font(Signal.sans(12, .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Signal.inkMuted)
                }
            }
            .menuStyle(.button).buttonStyle(.plain).fixedSize()
            .help("Collections group \(noun) into named sets.")
            Spacer(minLength: 0)
        }
        .alert(naming?.collection == nil ? "New collection" : "Rename collection",
               isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: Binding(get: { naming?.text ?? "" }, set: { naming?.text = $0 }))
            Button("Cancel", role: .cancel) { naming = nil }
            Button("Save") { save() }
        }
    }

    var current: ItemCollection? { collections.first { $0.id == selected } }
    private func number(_ c: ItemCollection) -> Int { (collections.firstIndex { $0.id == c.id } ?? 0) + 1 }

    private func save() {
        guard let req = naming else { return }
        let name = req.text.trimmingCharacters(in: .whitespaces)
        naming = nil
        guard !name.isEmpty else { return }
        if let id = req.collection {
            store.editShow { s in if let i = s[keyPath: path].firstIndex(where: { $0.id == id }) { s[keyPath: path][i].name = name } }
        } else {
            let c = ItemCollection(name: name)
            store.editShow { $0[keyPath: path].append(c) }
            selected = c.id
        }
    }

    /// What the panel shows: everything, or the chosen collection in its order.
    static func visible<T: Identifiable>(_ all: [T], in collection: ItemCollection?) -> [T] where T.ID == UUID {
        guard let c = collection else { return all }
        return c.items.compactMap { id in all.first { $0.id == id } }
    }
}

/// The Collections submenu on a macro or overlay: tick to add, untick to remove.
struct CollectionMembership: View {
    var path: WritableKeyPath<ShowConfig, [ItemCollection]>
    var itemID: UUID
    var store = Store.shared

    var body: some View {
        let collections = store.show[keyPath: path]
        Menu("Collections") {
            if collections.isEmpty { Text("No collections yet") }
            ForEach(Array(collections.enumerated()), id: \.element.id) { i, c in
                let on = c.items.contains(itemID)
                Button((on ? "✓ " : "") + "\(i + 1)  \(c.name)") {
                    store.editShow { s in
                        guard let j = s[keyPath: path].firstIndex(where: { $0.id == c.id }) else { return }
                        if on { s[keyPath: path][j].items.removeAll { $0 == itemID } } else { s[keyPath: path][j].items.append(itemID) }
                    }
                }
            }
        }
    }
}

/// The small number on a macro or overlay inside a collection: its place in it.
struct CollectionNumber: View {
    var n: Int
    var body: some View {
        Text("\(n)").font(Signal.mono(10, .semibold)).foregroundStyle(Signal.onAction)
            .padding(.horizontal, 4).frame(minWidth: 16, minHeight: 14)
            .background(RoundedRectangle(cornerRadius: 3).fill(Signal.accent))
    }
}
