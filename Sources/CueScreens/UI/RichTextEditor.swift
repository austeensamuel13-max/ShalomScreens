import AppKit
import SwiftUI

/// A text box's words with their formatting: select words and make them bold, italic, underlined, crossed
/// out, a color, highlighted, bigger or smaller, or another font. Command-B, I and U work while typing. The words
/// stay plain in `text`; the looks live in `spans` and follow every edit.
struct RichTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var spans: [TextSpan]?
    @Binding var selection: NSRange
    var fontName = "Figtree"
    var fontSize: CGFloat = 15
    var textColor: NSColor = .white
    var centered = false
    /// Typing on the slide looks like the slide: the box's weight, italic, alignment, line spacing and
    /// vertical position. nil keeps the plain editor look.
    var weight: Int? = nil
    var italic = false
    var align: NSTextAlignment? = nil
    var lineSpacing: CGFloat = 0
    var vAlign: VAlign? = nil
    /// Takes the keyboard as soon as it appears (typing on the slide).
    var autoFocus = false
    /// Called when typing ends (Esc, or the words lose the keyboard), so the slide drops out of typing.
    var onEnd: (() -> Void)? = nil

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: RichTextEditor
        var applying = false
        init(_ p: RichTextEditor) { parent = p }

        func textDidChange(_ n: Notification) {
            guard !applying, let tv = n.object as? NSTextView else { return }
            let new = tv.string
            let old = parent.spans ?? [TextSpan(text: parent.text)]
            let fitted = RichText.reconcile(RichText.fit(old, to: parent.text), to: new)
            parent.text = new
            parent.spans = (fitted?.isEmpty ?? true) || fitted?.allSatisfy({ $0.look.isPlain }) == true ? nil : fitted
            restyle(tv)
        }

        func textDidEndEditing(_ n: Notification) {
            if let end = parent.onEnd { DispatchQueue.main.async { end() } }
        }

        func textView(_ tv: NSTextView, doCommandBy sel: Selector) -> Bool {
            if sel == #selector(NSResponder.cancelOperation(_:)), let end = parent.onEnd {
                tv.window?.makeFirstResponder(nil); end(); return true
            }
            return false
        }

        func textViewDidChangeSelection(_ n: Notification) {
            guard !applying, let tv = n.object as? NSTextView else { return }
            let r = tv.selectedRange()
            if r != parent.selection { DispatchQueue.main.async { self.parent.selection = r } }
        }

        func restyle(_ tv: NSTextView) {
            applying = true
            let sel = tv.selectedRange()
            tv.textStorage?.setAttributedString(parent.shown)
            place(tv)
            tv.setSelectedRange(NSRange(location: min(sel.location, (tv.string as NSString).length), length: 0))
            if sel.length > 0, sel.location + sel.length <= (tv.string as NSString).length { tv.setSelectedRange(sel) }
            applying = false
        }

        /// Sits the words top, middle or bottom in the box, as the slide does.
        func place(_ tv: NSTextView) {
            guard let v = parent.vAlign, let lm = tv.layoutManager, let tc = tv.textContainer, let sv = tv.enclosingScrollView else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height
            let room = sv.contentSize.height - used
            let top: CGFloat = v == .top ? 4 : (v == .bottom ? max(4, room - 4) : max(4, room / 2))
            if abs(tv.textContainerInset.height - top) > 0.5 { tv.textContainerInset = NSSize(width: 4, height: top) }
        }

        /// Command-B, I and U on the selection.
        func toggle(_ tv: NSTextView, _ key: String) {
            let r = tv.selectedRange()
            let range = r.length > 0 ? r : NSRange(location: 0, length: (parent.text as NSString).length)
            let now = RichText.common(parent.spans, text: parent.text, range: range)
            parent.spans = RichText.apply(parent.spans, text: parent.text, range: range) { l in
                switch key {
                case "b": l.bold = now.bold == true ? nil : true
                case "i": l.italic = now.italic == true ? nil : true
                default: l.underline = now.underline == true ? nil : true
                }
            }
            restyle(tv)
        }
    }

    final class TextView: NSTextView {
        weak var owner: Coordinator?
        override func performKeyEquivalent(with e: NSEvent) -> Bool {
            if e.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, let k = e.charactersIgnoringModifiers?.lowercased(),
               ["b", "i", "u"].contains(k), window?.firstResponder === self, let owner {
                owner.toggle(self, k)
                return true
            }
            return super.performKeyEquivalent(with: e)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        let tv = TextView()
        tv.owner = context.coordinator
        tv.isRichText = false
        tv.allowsUndo = true
        tv.drawsBackground = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.delegate = context.coordinator
        tv.textContainerInset = NSSize(width: 4, height: 6)
        tv.isVerticallyResizable = true
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.insertionPointColor = textColor
        scroll.documentView = tv
        context.coordinator.restyle(tv)
        if autoFocus {
            DispatchQueue.main.async { tv.window?.makeFirstResponder(tv); tv.selectAll(nil) }
        }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text || !(tv.textStorage?.isEqual(to: shown) ?? true) {
            context.coordinator.restyle(tv)
        } else {
            context.coordinator.place(tv)
        }
    }

    var shown: NSAttributedString {
        RichTextEditor.attributed(text, spans, name: fontName, size: fontSize, color: textColor, centered: centered,
                                  weight: weight, italic: italic, align: align, lineSpacing: lineSpacing)
    }

    /// The words as the editor shows them: each run's look in a readable size.
    static func attributed(_ text: String, _ spans: [TextSpan]?, name: String, size: CGFloat, color: NSColor, centered: Bool,
                           weight: Int? = nil, italic: Bool = false, align: NSTextAlignment? = nil, lineSpacing: CGFloat = 0) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let para = NSMutableParagraphStyle()
        para.alignment = align ?? (centered ? .center : .natural)
        para.lineSpacing = lineSpacing
        for sp in RichText.fit(spans ?? [TextSpan(text: text)], to: text) {
            let s = CGFloat(sp.scale ?? 1) * size
            let family = sp.font ?? name
            var font: NSFont
            if let w = weight {
                // The style names a family and a 100-900 weight; AppKit weights run 0-15 (5 regular, 9 bold).
                let aw = max(1, min(14, Int((Double(w) - 400) / 100 * 1.4 + 5)))
                font = NSFontManager.shared.font(withFamily: family, traits: italic ? .italicFontMask : [], weight: aw, size: s)
                    ?? NSFont(name: family, size: s) ?? NSFont.systemFont(ofSize: s)
            } else {
                font = NSFont(name: family, size: s) ?? NSFont.systemFont(ofSize: s)
            }
            var traits: NSFontTraitMask = []
            if sp.bold == true { traits.insert(.boldFontMask) }
            if sp.italic == true { traits.insert(.italicFontMask) }
            if !traits.isEmpty { font = NSFontManager.shared.convert(font, toHaveTrait: traits) }
            var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: sp.color.map { NSColor($0.color) } ?? color, .paragraphStyle: para]
            if sp.underline == true { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            if sp.strike == true { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let h = sp.highlight { a[.backgroundColor] = NSColor(h.color) }
            out.append(NSAttributedString(string: sp.text, attributes: a))
        }
        return out
    }
}

/// The format bar over a rich text box: applies to the selected words, or the whole box when nothing is selected.
struct RichFormatBar: View {
    @Binding var text: String
    @Binding var spans: [TextSpan]?
    var selection: NSRange
    var fonts = TextStyleEditor.families

    private var range: NSRange {
        selection.length > 0 ? selection : NSRange(location: 0, length: (text as NSString).length)
    }
    private var now: RunLook { RichText.common(spans, text: text, range: range) }

    var body: some View {
        HStack(spacing: 4) {
            toggle("bold", "B", now.bold == true) { $0.bold = now.bold == true ? nil : true }
            toggle("italic", "I", now.italic == true) { $0.italic = now.italic == true ? nil : true }
            toggle("underline", "U", now.underline == true) { $0.underline = now.underline == true ? nil : true }
            toggle("strikethrough", "S", now.strike == true) { $0.strike = now.strike == true ? nil : true }
            Divider().frame(height: 16)
            ColorPicker("", selection: Binding(get: { now.color?.color ?? .white }, set: { c in change { $0.color = RGBA(c) } }))
                .labelsHidden().help("Color of the selected words")
            Menu {
                ForEach([("Yellow", RGBA(r: 1, g: 0.85, b: 0.1, a: 0.85)), ("Blue", RGBA(r: 0.2, g: 0.5, b: 1, a: 0.85)),
                         ("Black", RGBA(r: 0, g: 0, b: 0, a: 0.75)), ("White", RGBA(r: 1, g: 1, b: 1, a: 0.9))], id: \.0) { name, c in
                    Button(name) { change { $0.highlight = c } }
                }
                Divider()
                Button("No highlight") { change { $0.highlight = nil } }
            } label: { Image(systemName: "highlighter") }
            .fixedSize().help("Highlight behind the selected words")
            Menu {
                ForEach([0.5, 0.75, 0.9, 1.0, 1.25, 1.5, 2.0], id: \.self) { s in
                    Button(s == 1 ? "As the box (100%)" : "\(Int(s * 100))%") { change { $0.scale = s == 1 ? nil : s } }
                }
            } label: { Text(now.scale.map { "\(Int($0 * 100))%" } ?? "Size") }
            .fixedSize().help("Size of the selected words, against the box's size")
            Menu {
                Button("As the box") { change { $0.font = nil } }
                Divider()
                ForEach(fonts.prefix(80), id: \.self) { f in Button(f) { change { $0.font = f } } }
            } label: { Text(now.font ?? "Font") }
            .fixedSize()
            Spacer()
            Button("Clear") { change { $0 = RunLook() } }.buttonStyle(.link).help("Back to the box's own look")
        }
        .controlSize(.small)
        .font(Signal.sans(12))
    }

    private func toggle(_ help: String, _ label: String, _ on: Bool, _ f: @escaping (inout RunLook) -> Void) -> some View {
        Button { change(f) } label: {
            Text(label)
                .font(.system(size: 12, weight: label == "B" ? .heavy : .medium))
                .italic(label == "I").underline(label == "U").strikethrough(label == "S")
                .frame(width: 22, height: 20)
                .background(RoundedRectangle(cornerRadius: 4).fill(on ? Signal.accentSoft : Color.clear))
        }
        .buttonStyle(.plain).help(help.capitalized + " (selected words)")
    }

    private func change(_ f: (inout RunLook) -> Void) {
        spans = RichText.apply(spans, text: text, range: range, f)
    }
}
