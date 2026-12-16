import AppKit
import SwiftUI

// Show mode, as the church sets it up. In Show mode each gated part of
// the window is open, locked or hidden by the library's `ShowProfile`. While
// customizing, everything shows, each part carries a badge, and a click on the
// part (or its badge) moves it to its next state.

@MainActor
extension UIState {
    /// What this part of the window is right now. Edit mode and customizing leave everything open.
    func gate(_ g: ShowGate) -> GateState {
        guard showMode, !customizingShow else { return .open }
        return Store.shared.show.showProfile.state(g)
    }
    func shows(_ g: ShowGate) -> Bool { gate(g) != .hidden }

    /// For actions: true when allowed; otherwise a beep and a line in the log.
    @discardableResult
    func allows(_ g: ShowGate) -> Bool {
        if gate(g) == .open { return true }
        NSSound.beep()
        Live.shared.log("\(g.title) is locked in Show mode")
        return false
    }

    func cycle(_ g: ShowGate) {
        Store.shared.editShow { s in s.showProfile.set(g, s.showProfile.next(g)) }
    }

    /// Opens the customizer: Show mode on, every part showing with its badge.
    func customizeShowMode() {
        customizeFromEdit = !showMode
        if !showMode { Live.shared.perform(.showMode(true), source: "operator") }
        customizingShow = true
    }

    /// Done (or Escape): leaves customizing, back in the mode it started from.
    func finishCustomizing() {
        customizingShow = false
        if customizeFromEdit { customizeFromEdit = false; Live.shared.perform(.showMode(false), source: "operator") }
    }
}

extension View {
    /// A part of the window Show mode can gate. `disables`: when locked, the
    /// controls inside stop working (off for parts whose locks are checked
    /// action by action, like a list you can still pick from).
    /// `compact`: a small control (toolbar, a picker), whose badge is its state's icon only.
    func showGate(_ g: ShowGate, disables: Bool = true, compact: Bool = false) -> some View {
        modifier(ShowGateModifier(gate: g, disables: disables, compact: compact))
    }
}

struct ShowGateModifier: ViewModifier {
    var gate: ShowGate
    var disables: Bool
    var compact = false
    var ui = UIState.shared
    var store = Store.shared

    @ViewBuilder func body(content: Content) -> some View {
        if ui.customizingShow {
            let state = store.show.showProfile.state(gate)
            content
                .allowsHitTesting(false)
                .opacity(state == .hidden ? 0.35 : 1)
                .overlay {
                    RoundedRectangle(cornerRadius: Signal.rSM)
                        .strokeBorder(state == .open ? Signal.lineStrong : (state == .locked ? Signal.warning : Signal.danger),
                                      style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .background(Color.black.opacity(0.001))   // the whole part takes the click
                        .contentShape(Rectangle())
                        .onTapGesture { ui.cycle(gate) }
                }
                .overlay(alignment: compact ? .topLeading : .topTrailing) {
                    GateBadge(gate: gate, compact: compact).padding(compact ? 0 : 2).offset(x: compact ? -6 : 0, y: compact ? -6 : 0)
                }
        } else {
            switch ui.gate(gate) {
            case .hidden: EmptyView()
            case .locked:
                content
                    .disabled(disables)
                    .overlay(alignment: .topTrailing) {
                        Image(systemName: "lock.fill").font(.system(size: 8)).foregroundStyle(Signal.warning)
                            .padding(3).allowsHitTesting(false)
                    }
                    .help("Locked in Show mode: \(gate.detail)")
            case .open: content
            }
        }
    }
}

/// The badge on a gated part while customizing: its name and state; click to change.
struct GateBadge: View {
    var gate: ShowGate
    var compact = false
    var store = Store.shared

    var body: some View {
        let state = store.show.showProfile.state(gate)
        Button { UIState.shared.cycle(gate) } label: {
            HStack(spacing: 4) {
                Image(systemName: state.icon).font(.system(size: 9, weight: .semibold))
                if !compact { Text("\(gate.title): \(state.title)").font(Signal.sans(10, .semibold)).lineLimit(1).fixedSize() }
            }
            .foregroundStyle(state == .open ? Signal.ink : (state == .locked ? Signal.warning : Signal.danger))
            .padding(.horizontal, compact ? 4 : 6).frame(height: 18)
            .background(Capsule().fill(state == .open ? Signal.surfaceRaised : (state == .locked ? Signal.warningSoft : Signal.dangerSoft)))
            .overlay(Capsule().stroke(Signal.lineStrong, lineWidth: 0.5))
        }
        .buttonStyle(.plain)
        .help("\(gate.title) in Show mode: \(state.title.lowercased()). Click for \(store.show.showProfile.next(gate).title.lowercased()).")
    }
}

/// A row of badges for parts that are tabs or actions with no single place
/// of their own (the tabs of a column, the slide grid's two locks).
struct GateChips: View {
    var gates: [ShowGate]
    var body: some View {
        if UIState.shared.customizingShow {
            FlowRow(spacing: 4) {
                ForEach(gates) { GateBadge(gate: $0) }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Signal.warningSoft.opacity(0.6))
        }
    }
}

/// The amber strip under the toolbar while customizing.
struct CustomizeShowBanner: View {
    var ui = UIState.shared
    var body: some View {
        if ui.customizingShow {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.below.square.filled.and.square").foregroundStyle(Signal.warning)
                Text("Customizing Show mode. Click any part to switch it: open, locked or hidden. Next, Previous and Clear all always work.")
                    .font(Signal.sans(12, .semibold)).foregroundStyle(Signal.warning).lineLimit(2)
                Spacer(minLength: 8)
                Button("Reset to standard") { Store.shared.editShow { $0.showProfile = ShowProfile() } }
                    .buttonStyle(.plain).font(Signal.sans(12)).foregroundStyle(Signal.inkMuted)
                    .help("Show mode as it came: presentation only, the rest hidden")
                PillButton(title: "Done", prominent: true) { ui.finishCustomizing() }
                    .keyboardShortcut(.cancelAction)
                    .help("Finish customizing (Escape)")
            }
            .padding(.horizontal, 16).frame(height: 40)
            .background(Signal.warningSoft)
            .overlay(alignment: .bottom) { Hairline() }
        }
    }
}

/// Lays badges out in rows, wrapping at the column's edge.
struct FlowRow: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0, widest: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > 0 && x + s.width > width { y += row + spacing; x = 0; row = 0 }
            x += s.width + spacing; row = max(row, s.height); widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + row)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x > bounds.minX && x + s.width > bounds.maxX { y += row + spacing; x = bounds.minX; row = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; row = max(row, s.height)
        }
    }
}
