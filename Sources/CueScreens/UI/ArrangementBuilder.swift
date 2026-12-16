import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A song section dragged within the arrangement builder.
    static let cueScreensSection = UTType(exportedAs: "com.churchfront.cuescreens.section")
}

/// A section being dragged: from the palette (`from` nil) or from a place in
/// the arrangement.
struct SectionDrag: Codable, Transferable {
    var groupID: UUID
    var from: Int?
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .cueScreensSection)
    }
}

/// Building an arrangement: the song's sections
/// as chips along the top; the arrangement as a row below, in singing order,
/// repeats and all. Click or drag a section in, drag to reorder, right-click
/// to duplicate or remove.
struct ArrangementBuilder: View {
    @Binding var presentation: Presentation
    var compact = false
    @State private var renaming = false
    @State private var dropAt: Int?

    private var index: Int? { presentation.arrangements.firstIndex { $0.id == presentation.arrangementID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            toolbar
            palette
            if let ai = index {
                timeline(ai)
            } else {
                Text(presentation.arrangements.isEmpty
                     ? "The slides play in the order the sections are written. Make an arrangement to sing them in another order, with repeats."
                     : "Playing the sections as written. Choose an arrangement above, or make a new one.")
                    .font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
        }
    }

    // MARK: Choosing and naming

    private var toolbar: some View {
        HStack(spacing: 10) {
            Caps("Arrangement")
            Picker("", selection: $presentation.arrangementID) {
                Text("Sections as written").tag(UUID?.none)
                ForEach(presentation.arrangements) { Text($0.name).tag(Optional($0.id)) }
            }
            .labelsHidden().fixedSize()
            if let ai = index {
                if renaming {
                    TextField("Name", text: $presentation.arrangements[ai].name)
                        .textFieldStyle(.roundedBorder).frame(width: 180)
                        .onSubmit { renaming = false }
                }
                Button(renaming ? "Done" : "Rename") { renaming.toggle() }.buttonStyle(.link)
                Button("Duplicate") {
                    var a = presentation.arrangements[ai]
                    a.id = UUID(); a.name += " copy"
                    presentation.arrangements.append(a)
                    presentation.arrangementID = a.id
                }
                .buttonStyle(.link)
                Button("Delete", role: .destructive) {
                    presentation.arrangements.remove(at: ai)
                    presentation.arrangementID = nil
                }
                .buttonStyle(.link)
            }
            Spacer()
            Menu("New arrangement") {
                Button("Every section once") { make(presentation.groups.map(\.id)) }
                Button("Empty: I'll add sections") { make([]) }
                if let ai = index { Button("Copy of \(presentation.arrangements[ai].name)") { make(presentation.arrangements[ai].groupIDs) } }
            }
            .fixedSize()
        }
        .font(Signal.sans(12))
    }

    private func make(_ ids: [UUID]) {
        let n = presentation.arrangements.count + 1
        let a = Arrangement(name: n == 1 ? "Default" : "Arrangement \(n)", groupIDs: ids)
        presentation.arrangements.append(a)
        presentation.arrangementID = a.id
        renaming = true
    }

    // MARK: The song's sections

    private var palette: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(presentation.groups) { g in
                    SectionChip(group: g, slides: g.slides.count)
                        .onTapGesture { append(g.id) }
                        .draggable(SectionDrag(groupID: g.id, from: nil)) { SectionChip(group: g, slides: g.slides.count) }
                        .help(index == nil ? "Make an arrangement first" : "Click to add to the end, or drag into place")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func append(_ id: UUID) {
        if index == nil { make([]) }
        if let ai = index { presentation.arrangements[ai].groupIDs.append(id) }
    }

    // MARK: The arrangement

    private func timeline(_ ai: Int) -> some View {
        let ids = presentation.arrangements[ai].groupIDs
        let total = ids.compactMap { id in presentation.groups.first { $0.id == id }?.slides.count }.reduce(0, +)
        return VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 4) {
                    ForEach(Array(ids.enumerated()), id: \.offset) { i, id in
                        if let g = presentation.groups.first(where: { $0.id == id }) {
                            HStack(spacing: 0) {
                                insertMark(i)
                                SectionChip(group: g, slides: g.slides.count, removable: true) { remove(ai, i) }
                                    .draggable(SectionDrag(groupID: id, from: i)) { SectionChip(group: g, slides: g.slides.count) }
                                    .contextMenu {
                                        Button("Duplicate") { presentation.arrangements[ai].groupIDs.insert(id, at: i + 1) }
                                        if i > 0 { Button("Move left") { presentation.arrangements[ai].groupIDs.swapAt(i, i - 1) } }
                                        if i < ids.count - 1 { Button("Move right") { presentation.arrangements[ai].groupIDs.swapAt(i, i + 1) } }
                                        Divider()
                                        Button("Remove", role: .destructive) { remove(ai, i) }
                                    }
                            }
                            .dropDestination(for: SectionDrag.self) { items, _ in drop(items, at: i, ai) } isTargeted: { on in
                                if on { dropAt = i } else if dropAt == i { dropAt = nil }
                            }
                        }
                    }
                    // The end of the row takes drops too.
                    HStack {
                        insertMark(ids.count)
                        Text(ids.isEmpty ? "Click or drag sections here, in the order you'll sing them" : "Drop here to add at the end")
                            .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).padding(.horizontal, 10)
                    }
                    .frame(minWidth: 220, minHeight: 34, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 6).stroke(Brand.line, style: StrokeStyle(lineWidth: 1, dash: [4])))
                    .dropDestination(for: SectionDrag.self) { items, _ in drop(items, at: ids.count, ai) } isTargeted: { on in
                        if on { dropAt = ids.count } else if dropAt == ids.count { dropAt = nil }
                    }
                }
                .padding(.vertical, 4)
            }
            Text("\(ids.count) sections, \(total) slides. Drag to reorder; right-click to duplicate.")
                .font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
        }
    }

    @ViewBuilder private func insertMark(_ i: Int) -> some View {
        RoundedRectangle(cornerRadius: 1).fill(dropAt == i ? Signal.accent : .clear).frame(width: 3, height: 30).padding(.trailing, 2)
    }

    private func remove(_ ai: Int, _ i: Int) {
        guard presentation.arrangements[ai].groupIDs.indices.contains(i) else { return }
        presentation.arrangements[ai].groupIDs.remove(at: i)
    }

    /// Moves (from the row) or inserts (from the palette) at position `at`.
    private func drop(_ items: [SectionDrag], at: Int, _ ai: Int) -> Bool {
        dropAt = nil
        var ids = presentation.arrangements[ai].groupIDs
        var at = at
        for item in items {
            if let from = item.from, ids.indices.contains(from) {
                ids.remove(at: from)
                if from < at { at -= 1 }
            }
            ids.insert(item.groupID, at: min(max(0, at), ids.count))
            at += 1
        }
        presentation.arrangements[ai].groupIDs = ids
        return true
    }
}

/// A section as a colored chip, with its slide count.
struct SectionChip: View {
    var group: SlideGroup
    var slides: Int
    var removable = false
    var onRemove: () -> Void = {}

    var body: some View {
        HStack(spacing: 5) {
            Text(group.name).font(Signal.sans(12, .bold)).lineLimit(1)
            Text("\(slides)").font(Signal.mono(10)).opacity(0.7)
            if removable {
                Button(action: onRemove) { Image(systemName: "xmark").font(.system(size: 8, weight: .bold)) }
                    .buttonStyle(.plain).help("Remove from this arrangement")
            }
        }
        .foregroundStyle(group.color.textOn)
        .padding(.horizontal, 9).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 6).fill(group.color.color))
        .contentShape(Rectangle())
    }
}

/// The builder in a sheet, for the slide grid.
struct ArrangementSheet: View {
    var presentationID: UUID
    var store = Store.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(store.presentation(presentationID)?.name ?? "").font(Signal.sans(18, .bold))
            ArrangementBuilder(presentation: store.binding(presentationID))
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }
        .padding(20).frame(width: 920)
    }
}
