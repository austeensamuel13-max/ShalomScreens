import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// A slide (or a song's section) dragged within the slide grid.
    static let cueScreensSlide = UTType(exportedAs: "com.churchfront.cuescreens.slide")
}

/// What is being dragged in the slide grid and where it would land. One drag at a
/// time, inside this app, so the drop reads the source from here.
@Observable @MainActor
final class SlideDragState {
    static let shared = SlideDragState()

    /// A cell: which presentation, which playlist spot (nil on its own), which slide in the
    /// order shown, and which section of that order it belongs to.
    struct Spot: Equatable {
        var presentationID: UUID
        var item: Int?
        var index: Int
        var groupIndex: Int

        func sameList(_ o: Spot) -> Bool { o.presentationID == presentationID && o.item == item }
    }

    var source: Spot?
    var target: Spot?

    /// Where to draw the insert line on a cell: before it, after it, or not at all. A song
    /// shows it at the edge of the section it would land beside.
    enum Mark { case none, before, after }

    func mark(for cell: Spot, sections: Bool, firstInSection: Bool, lastInSection: Bool) -> Mark {
        guard let s = source, let t = target, s.sameList(cell), t.sameList(cell) else { return .none }
        let later = s.index < t.index
        if sections {
            guard s.groupIndex != t.groupIndex, cell.groupIndex == t.groupIndex else { return .none }
            if later { return lastInSection ? .after : .none }
            return firstInSection ? .before : .none
        }
        guard s.index != t.index, cell.index == t.index else { return .none }
        return later ? .after : .before
    }

    /// Whether this cell is part of what's being dragged (dimmed while it moves).
    func isMoving(_ cell: Spot, sections: Bool) -> Bool {
        guard let s = source, s.sameList(cell), target != nil else { return false }
        return sections ? s.groupIndex == cell.groupIndex : s.index == cell.index
    }
}

/// The slide grid's one drop target per cell. On macOS the innermost drop target
/// wins, so this also takes what `takesCommands` took (commands, media, files from
/// Finder) and the cell's `SlideThumb` is told not to add its own.
/// Drag a slide onto another to move it there; a song moves whole sections. A line in the
/// gap shows where it will land.
struct SlideReorder: ViewModifier {
    var spot: SlideDragState.Spot
    var slideID: UUID
    var arrangement: UUID?
    var sections: Bool
    var firstInSection: Bool
    var lastInSection: Bool
    var enabled: Bool
    /// The cell can be picked up (off in Show mode); drops onto it still follow `enabled`.
    var draggable: Bool = true
    /// Half the grid's spacing between cells, so the line sits in the middle of the gap.
    var gap: CGFloat = 7
    @State private var commandOver = false
    private var drag: SlideDragState { SlideDragState.shared }

    func body(content: Content) -> some View {
        let mark = enabled ? drag.mark(for: spot, sections: sections, firstInSection: firstInSection, lastInSection: lastInSection) : .none
        content
            .opacity(enabled && drag.isMoving(spot, sections: sections) ? 0.35 : 1)
            .overlay {
                if commandOver {
                    RoundedRectangle(cornerRadius: 4).fill(Signal.accent.opacity(0.25))
                        .overlay(Image(systemName: "plus.circle.fill").font(.system(size: 26)).foregroundStyle(.white))
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: mark == .after ? .trailing : .leading) {
                if mark != .none { InsertLine().offset(x: mark == .after ? gap : -gap).allowsHitTesting(false) }
            }
            .modifier(DragSource(enabled: enabled && draggable, spot: spot))
            .onDrop(of: [.cueScreensSlide, .cueScreensCommand, .fileURL],
                    delegate: SlideMoveDrop(spot: spot, slideID: slideID, arrangement: arrangement, commandOver: $commandOver))
    }
}

/// The insert line: a bright bar with round ends, the cell's full height.
private struct InsertLine: View {
    var body: some View {
        Capsule().fill(Signal.accent)
            .frame(width: 4)
            .padding(.vertical, -4)
            .shadow(color: Signal.accent.opacity(0.7), radius: 4)
            .overlay(alignment: .top) { Circle().fill(Signal.accent).frame(width: 10, height: 10).offset(y: -8) }
            .overlay(alignment: .bottom) { Circle().fill(Signal.accent).frame(width: 10, height: 10).offset(y: 8) }
            .frame(width: 0)
    }
}

/// Makes the cell draggable, only where slides may be edited.
private struct DragSource: ViewModifier {
    var enabled: Bool
    var spot: SlideDragState.Spot
    func body(content: Content) -> some View {
        if enabled {
            content.onDrag {
                SlideDragState.shared.source = spot
                SlideDragState.shared.target = nil
                let provider = NSItemProvider()
                let text = "\(spot.presentationID.uuidString) \(spot.index)"
                provider.registerDataRepresentation(forTypeIdentifier: UTType.cueScreensSlide.identifier, visibility: .ownProcess) { done in
                    done(Data(text.utf8), nil)
                    return nil
                }
                return provider
            }
        } else {
            content
        }
    }
}

@MainActor
struct SlideMoveDrop: DropDelegate {
    var spot: SlideDragState.Spot
    var slideID: UUID
    var arrangement: UUID?
    @Binding var commandOver: Bool
    private var drag: SlideDragState { SlideDragState.shared }

    private func isSlide(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.cueScreensSlide]) }

    func validateDrop(info: DropInfo) -> Bool {
        if isSlide(info) { return drag.source.map { $0.sameList(spot) } ?? false }
        return info.hasItemsConforming(to: [.cueScreensCommand, .fileURL])
    }

    func dropEntered(info: DropInfo) {
        if isSlide(info) { drag.target = spot } else { commandOver = true }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        if isSlide(info) {
            if drag.target != spot { drag.target = spot }
            return DropProposal(operation: .move)
        }
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        if drag.target == spot { drag.target = nil }
        commandOver = false
    }

    func performDrop(info: DropInfo) -> Bool {
        commandOver = false
        if isSlide(info) { return moveSlides() }
        // A command, media or a file from Finder, as `takesCommands` does.
        guard UIState.shared.allows(.editSlides) else { return false }
        let providers = info.itemProviders(for: [.cueScreensCommand, .fileURL])
        guard !providers.isEmpty else { return false }
        let (sid, pid) = (slideID, spot.presentationID)
        for provider in providers {
            _ = provider.loadTransferable(type: SlideCommand.self) { result in
                guard case .success(let c) = result else { return }
                Task { @MainActor in _ = Store.shared.drop([c], onSlide: sid, in: pid) }
            }
        }
        return true
    }

    private func moveSlides() -> Bool {
        defer { drag.source = nil; drag.target = nil }
        guard let s = drag.source, s.sameList(spot), UIState.shared.allows(.editSlides),
              var p = Store.shared.presentation(spot.presentationID) else { return false }
        let what = p.playOrder(arrangement)[safe: s.index].map { p.movesWholeSections ? $0.group.name : "slide \(s.index + 1)" } ?? "slide"
        guard p.moveSlides(from: s.index, to: spot.index, arrangement: arrangement) else { return false }
        Store.shared.update(p)
        Live.shared.log("Moved \(what) in \(p.name)")
        return true
    }
}
