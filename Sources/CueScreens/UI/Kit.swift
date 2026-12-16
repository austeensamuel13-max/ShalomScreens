import SwiftUI

// The small set of pieces every Programmer, Engineer and Broadcast page is built from, so the pages
// read as one app: a page header, panels, section labels, kind tags, status chips, label and value rows,
// page navigation rows, and the four-mode switch in the toolbar.

/// The switch between Operator, Programmer, Engineer and Broadcast, always in the toolbar.
struct ModeSwitch: View {
    var ui = UIState.shared
    var body: some View {
        HStack(spacing: 2) {
            ForEach(UIState.Mode.visible) { m in
                let on = ui.mode == m
                Button { ui.mode = m } label: {
                    Text(m.rawValue.uppercased())
                        .font(Signal.sans(10.5, .bold)).tracking(10.5 * 0.08)
                        .lineLimit(1).fixedSize()
                        .foregroundStyle(on ? Signal.accent : Signal.inkSubtle)
                        .padding(.horizontal, 10).frame(height: 24)
                        .background(Capsule().fill(on ? Signal.surfaceRaised : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(m.help)
                .accessibilityLabel(m.rawValue)
            }
        }
        .padding(3)
        .background(Capsule().fill(Signal.surfaceSunken))
        .overlay(Capsule().stroke(Signal.line))
    }
}

/// The top of a page: a small accent eyebrow, the title in caps, and a line about what the page is for.
struct PageHeader<Trailing: View>: View {
    var eyebrow: String
    var title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(eyebrow.uppercased()).font(Signal.eyebrow).tracking(11 * 0.14).foregroundStyle(Signal.accent)
                Text(title.uppercased()).font(Signal.sans(20, .bold)).tracking(0.4)
                if let subtitle { Text(subtitle).font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle) }
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}
extension PageHeader where Trailing == EmptyView {
    init(eyebrow: String, title: String, subtitle: String? = nil) {
        self.init(eyebrow: eyebrow, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// A raised panel on the page ground, with an optional caps title row.
struct KitPanel<Content: View, Trailing: View>: View {
    var title: String? = nil
    var note: String? = nil
    var padded = true
    @ViewBuilder var trailing: Trailing
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: 10) {
                    LabelText(title, size: 11).foregroundStyle(Signal.ink)
                    if let note { Text(note).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle).lineLimit(1) }
                    Spacer(minLength: 8)
                    trailing
                }
                .padding(.horizontal, 14).frame(height: 38)
                Hairline()
            }
            content.padding(padded ? 14 : 0)
        }
        .background(RoundedRectangle(cornerRadius: Signal.rMD).fill(Signal.surface))
        .overlay(RoundedRectangle(cornerRadius: Signal.rMD).stroke(Signal.line))
        .clipShape(RoundedRectangle(cornerRadius: Signal.rMD))
    }
}
extension KitPanel where Trailing == EmptyView {
    init(title: String? = nil, note: String? = nil, padded: Bool = true, @ViewBuilder content: () -> Content) {
        self.init(title: title, note: note, padded: padded, trailing: { EmptyView() }, content: content)
    }
}

/// A caps label above a group of controls.
struct SectionLabel: View {
    var text: String
    var trailing: String? = nil
    init(_ text: String, trailing: String? = nil) { self.text = text; self.trailing = trailing }
    var body: some View {
        HStack {
            Text(text.uppercased()).font(Signal.sans(10, .bold)).tracking(10 * 0.14).foregroundStyle(Signal.inkSubtle)
            Spacer(minLength: 6)
            if let trailing { Text(trailing).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle) }
        }
    }
}

/// A short caps tag that says what kind of thing a row is: SDI, NDI, Dante, Look, Timer, Loop...
struct KindTag: View {
    var text: String
    var tint: Color = Signal.accent
    var filled = false
    init(_ text: String, tint: Color = Signal.accent, filled: Bool = false) { self.text = text; self.tint = tint; self.filled = filled }
    var body: some View {
        Text(text.uppercased())
            .font(Signal.sans(9, .bold)).tracking(0.9)
            .foregroundStyle(tint)
            .padding(.horizontal, 6).frame(minWidth: 52, minHeight: 18)
            .background(RoundedRectangle(cornerRadius: Signal.rXS).fill(filled ? tint.opacity(0.14) : Signal.bg))
            .overlay(RoundedRectangle(cornerRadius: Signal.rXS).stroke(filled ? .clear : Signal.line))
    }
}

/// A status word on its own wash: Locked, Live, Ready, Free, Off. Never colour alone.
struct StatusChip: View {
    enum Tone { case good, warn, bad, live, off }
    var text: String
    var tone: Tone
    init(_ text: String, _ tone: Tone) { self.text = text; self.tone = tone }
    var body: some View {
        let (fg, bg): (Color, Color) = switch tone {
        case .good: (Signal.success, Signal.successSoft)
        case .warn: (Signal.warning, Signal.warningSoft)
        case .bad: (Signal.danger, Signal.dangerSoft)
        case .live: (Signal.onDanger, Signal.program)
        case .off: (Signal.inkSubtle, Signal.surfaceRaised)
        }
        Text(text.uppercased())
            .font(Signal.sans(10, .bold)).tracking(0.9)
            .foregroundStyle(fg)
            .padding(.horizontal, 8).frame(height: 22)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(bg))
    }
}

/// A label on the left and its value or control on the right, for inspectors and settings.
struct FieldRow<Value: View>: View {
    var label: String
    @ViewBuilder var value: Value
    init(_ label: String, @ViewBuilder value: () -> Value) { self.label = label; self.value = value() }
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle).frame(width: 100, alignment: .leading)
            value.font(Signal.sans(12)).frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A row in a page navigation column (Engineer's I/O pages, Broadcast's pages).
struct NavRow: View {
    var icon: String
    var title: String
    var count: String? = nil
    var selected: Bool
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon).font(.system(size: 13)).frame(width: 18)
                Text(title).font(Signal.sans(13, selected ? .semibold : .regular))
                Spacer(minLength: 4)
                if let count { Text(count).font(Signal.mono(10)) .foregroundStyle(selected ? Signal.accent : Signal.inkSubtle) }
            }
            .foregroundStyle(selected ? Signal.accent : Signal.ink)
            .padding(.horizontal, 8).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: Signal.rSM).fill(selected ? Signal.accentSoft : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// The navigation column beside a mode's pages.
struct PageNav<Content: View>: View {
    var title: String
    var footnote: String? = nil
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            SectionLabel(title).padding(.horizontal, 8).padding(.bottom, 6)
            content
            Spacer(minLength: 0)
            if let footnote {
                Hairline()
                Text(footnote).font(Signal.sans(11)).foregroundStyle(Signal.inkSubtle)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8).padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 10).padding(.top, 14)
        .frame(width: 220)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Signal.surface)
        .overlay(alignment: .trailing) { Rectangle().fill(Signal.line).frame(width: 1) }
    }
}

/// The right-hand inspector column of a page, same width and padding everywhere.
struct InspectorColumn<Content: View>: View {
    var width: CGFloat = 340
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) { content }
                .padding(16).frame(width: width, alignment: .leading)
        }
        .frame(width: width)
        .clipped()
        .frame(maxHeight: .infinity)
        .background(Signal.surface)
        .overlay(alignment: .leading) { Rectangle().fill(Signal.line).frame(width: 1) }
    }
}

/// The eyebrow and name at the top of an inspector.
struct InspectorTitle: View {
    var eyebrow: String
    var title: String
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(eyebrow.uppercased()).font(Signal.sans(10, .bold)).tracking(1.4).foregroundStyle(Signal.accent)
            Text(title).font(Signal.sans(17, .bold)).lineLimit(2)
        }
    }
}

/// A row in a table-like list inside a panel: a hairline under it and the picked row lit.
struct ListRowBackground: ViewModifier {
    var selected: Bool
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 14).frame(minHeight: 46)
            .background(selected ? Signal.accentSoft : .clear)
            .overlay(alignment: .bottom) { Hairline() }
            .contentShape(Rectangle())
    }
}
extension View {
    func listRow(selected: Bool = false) -> some View { modifier(ListRowBackground(selected: selected)) }
}

/// An empty state: one calm line and, when there is one, the way to fix it.
struct EmptyNote: View {
    var text: String
    var body: some View {
        Text(text).font(Signal.sans(12)).foregroundStyle(Signal.inkSubtle)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
    }
}

/// True when a settings page is shown inside Engineer, which draws its own header and padding.
private struct EmbeddedPageKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var embeddedPage: Bool {
        get { self[EmbeddedPageKey.self] }
        set { self[EmbeddedPageKey.self] = newValue }
    }
}
