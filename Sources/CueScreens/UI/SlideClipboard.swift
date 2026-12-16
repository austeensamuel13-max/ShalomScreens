import AppKit
import SwiftUI

/// Copy, paste, duplicate, add and delete slides from the slide grid, outside
/// the editor. Slides go on the pasteboard as JSON, with their words as
/// plain text for other apps; plain text from elsewhere pastes as new slides,
/// one per blank-line-separated block.
@MainActor
enum SlideClipboard {
    static let type = NSPasteboard.PasteboardType("com.churchfront.cuescreens.slides")

    /// Where a slide sits in its presentation's groups.
    static func locate(_ slideID: UUID, in p: Presentation) -> (group: Int, slide: Int)? {
        for (gi, g) in p.groups.enumerated() {
            if let si = g.slides.firstIndex(where: { $0.id == slideID }) { return (gi, si) }
        }
        return nil
    }

    static func copy(_ slideIDs: [UUID], from presentationID: UUID, pasteboard: NSPasteboard = .general) -> Bool {
        guard let p = Store.shared.presentation(presentationID) else { return false }
        let slides = slideIDs.compactMap { id in locate(id, in: p).map { p.groups[$0.group].slides[$0.slide] } }
        guard !slides.isEmpty, let data = try? JSONEncoder().encode(slides) else { return false }
        pasteboard.clearContents()
        pasteboard.declareTypes([type, .string], owner: nil)
        pasteboard.setData(data, forType: type)
        pasteboard.setString(slides.map(\.plainText).joined(separator: "\n\n"), forType: .string)
        return true
    }

    /// The slides on the pasteboard, with new ids, or nil when there is nothing usable.
    static func slidesOnPasteboard(_ pasteboard: NSPasteboard = .general) -> [Slide]? {
        if let data = pasteboard.data(forType: type), let slides = try? JSONDecoder().decode([Slide].self, from: data), !slides.isEmpty {
            return slides.map { var s = $0; s.id = UUID(); return s }
        }
        guard let text = pasteboard.string(forType: .string) else { return nil }
        let blocks = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return blocks.isEmpty ? nil : blocks.map { Slide.text($0) }
    }

    static var canPaste: Bool { slidesOnPasteboard() != nil }

    /// Pastes after `slideID` in its group, or at the end of the last group.
    @discardableResult
    static func paste(into presentationID: UUID, after slideID: UUID?, pasteboard: NSPasteboard = .general) -> [UUID] {
        guard let slides = slidesOnPasteboard(pasteboard) else { return [] }
        return insert(slides, into: presentationID, after: slideID)
    }

    @discardableResult
    static func insert(_ slides: [Slide], into presentationID: UUID, after slideID: UUID?) -> [UUID] {
        guard var p = Store.shared.presentation(presentationID), !slides.isEmpty else { return [] }
        if let id = slideID, let at = locate(id, in: p) {
            p.groups[at.group].slides.insert(contentsOf: slides, at: at.slide + 1)
        } else if p.groups.isEmpty {
            p.groups = [SlideGroup(name: "Slides", color: SlideGroup.defaultColor(for: "Slides"), slides: slides)]
        } else {
            p.groups[p.groups.count - 1].slides.append(contentsOf: slides)
        }
        Store.shared.update(p)
        return slides.map(\.id)
    }

    @discardableResult
    static func duplicate(_ slideID: UUID, in presentationID: UUID) -> UUID? {
        guard let p = Store.shared.presentation(presentationID), let at = locate(slideID, in: p) else { return nil }
        var copy = p.groups[at.group].slides[at.slide]
        copy.id = UUID()
        return insert([copy], into: presentationID, after: slideID).first
    }

    static func delete(_ slideID: UUID, in presentationID: UUID) {
        guard var p = Store.shared.presentation(presentationID), let at = locate(slideID, in: p) else { return }
        p.groups[at.group].slides.remove(at: at.slide)
        Store.shared.update(p)
    }

    /// The text slide the grid's New slide sheet adds: the presentation's
    /// theme lays it out, like a slide made from lyrics.
    static func newSlide(_ text: String) -> Slide { Slide.text(text.trimmingCharacters(in: .whitespacesAndNewlines)) }
}

struct NewSlideRequest: Identifiable {
    let id = UUID()
    var presentationID: UUID
    var after: UUID?
}

/// Type the words for a new slide without opening the editor.
struct NewSlideSheet: View {
    var request: NewSlideRequest
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Caps("New slide")
            Text(request.after == nil ? "Added at the end of the presentation." : "Added after the selected slide, in its group.")
                .font(Signal.bodySm).foregroundStyle(Signal.inkMuted)
            TextEditor(text: $text)
                .font(Signal.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(Signal.surfaceSunken))
                .overlay(RoundedRectangle(cornerRadius: Signal.rSM).stroke(Signal.line))
                .frame(height: 140)
            Text("Leave a blank line to make more than one slide.").font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
            HStack {
                Spacer()
                PillButton(title: "Cancel", quiet: true) { dismiss() }
                PillButton(title: "Add", prominent: true) {
                    let blocks = text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                    let slides = blocks.isEmpty ? [SlideClipboard.newSlide("")] : blocks.map(SlideClipboard.newSlide)
                    let ids = SlideClipboard.insert(slides, into: request.presentationID, after: request.after)
                    UIState.shared.selectedSlideID = ids.last
                    dismiss()
                }
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
        .padding(20)
        .frame(width: 440)
        .background(Signal.surface)
    }
}
