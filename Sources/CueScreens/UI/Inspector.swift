import SwiftUI
import AppKit

/// The right column: where it is going, what is on each layer, and the tools.
struct Inspector: View {
    @Bindable var ui = UIState.shared
    var store = Store.shared
    var live = Live.shared
    /// Classic scroll bars (a mouse plugged in, or "Always" in System Settings) take width; overlay ones do not.
    @State private var scrollerStyle = NSScroller.preferredScrollerStyle
    private var scrollerGutter: CGFloat {
        scrollerStyle == .legacy ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }
    /// The Outputs previews show one screen, picked by name, unless the operator asks for all of them.
    @AppStorage("outputsShowAll") private var outputsShowAll = false
    @AppStorage("outputsScreen") private var outputsScreen = ""
    @AppStorage("mixerOpen") private var mixerOpen = false

    var body: some View {
        // Show mode gives the whole column to a stacked multiview.
        if ui.showMode { ShowMultiview() } else { editBody }
    }

    private var editBody: some View {
        VStack(spacing: 0) {
            PanelHeader(title: "Outputs")   // the meter stands beside the previews now
            // The previews' height drags, so a wide inspector can show them big.
            if ui.shows(.outputPreviews) {
                // The grid's width is fixed from the space outside the scroll view, with room
                // kept for a classic scroll bar. Letting the bar's coming and going narrow the
                // previews made them shorter, which hid the bar, which made them taller again:
                // a layout loop AppKit aborts on at some heights (173 crashed at launch).
                HStack(spacing: 0) {
                    GeometryReader { geo in
                        ScrollView {
                            outputs.padding(.leading, 16).padding(.trailing, max(4, 16 - scrollerGutter)).padding(.bottom, 8)
                                .frame(width: max(0, geo.size.width - scrollerGutter))
                        }
                    }
                }
                    .frame(height: CGFloat(ui.outputsHeight))
                    .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
                        scrollerStyle = NSScroller.preferredScrollerStyle
                    }
                    .showGate(.outputPreviews)
                ResizeHandle(value: $ui.outputsHeight, range: UIState.outputsMin...900, reset: UIState.outputsDefault, growsDown: true)
            }
            PlayheadStrip()     // what is timed on the outputs, under the previews and above the mixer
            if mixerOpen { MixerPanel(); Hairline() }
            if ui.showMode {
                OperatorPanel()     // show mode runs the service from one panel, clear pinned at the top
            } else {
            IconTabs(items: UIState.Tool.visible.map { ($0, $0.rawValue, $0.icon) }, selection: $ui.tool)
                .background(Signal.surfaceHeader)
            GateChips(gates: UIState.Tool.allCases.map(\.gate))
                .padding(.bottom, 12)
            ScrollView {
                Group {
                    switch ui.tool {
                    case .timers: TimersTool()
                    case .messages: MessagesTool()
                    case .props: PropsTool()
                    case .macros: MacrosTool()
                    case .stage: StageTool()
                    case .sync: SyncTool()
                    case .record: BroadcastTool()
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 12)
                .disabled(ui.gate(ui.tool.gate) == .locked)   // a locked tool shows, but nothing in it changes
            }
            }
        }
        .background(Brand.panel)
    }

    // MARK: Outputs

    private var outputs: some View {
        let screens = store.show.screens.filter(\.enabled)
        let shown = shownScreen(in: screens)
        return VStack(alignment: .leading, spacing: 8) {
            if screens.count > 1 { outputsPicker(screens, shown: shown) }
            // The meter stands right beside the pictures, as tall as they are, with even gaps.
            Group {
            if outputsShowAll {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                    // Drag a preview onto another to reorder the screens; right-click to move one.
                    ForEach(screens) { s in
                        preview(s, uniform: true)
                            .draggable("screen:" + s.id.uuidString)
                            .dropDestination(for: String.self) { items, _ in
                                guard let raw = items.first, raw.hasPrefix("screen:"), let id = UUID(uuidString: String(raw.dropFirst(7))), id != s.id else { return false }
                                ScreenOrder.move(id, before: s.id)
                                return true
                            }
                            .contextMenu { ScreenOrder.menu(s.id) }
                            .help("\(s.name). Drag onto another screen to reorder them, or right-click to move it.")
                    }
                }
            } else if let s = shown {
                preview(s)
            }
            }
            // The pictures take the width left of a fixed meter column, which sits under the grid
            // toggle and is exactly as tall as the pictures, in one-screen and all-screens views alike.
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.trailing, 34)
            .overlay(alignment: .topTrailing) { MeterColumn().frame(width: 24) }
        }
    }

    /// The screen the single preview shows: the one picked, else the main audience screens
    /// (a screen named Side or Main with an output), else the first audience screen with an output.
    private func shownScreen(in screens: [ScreenConfig]) -> ScreenConfig? {
        if let s = screens.first(where: { $0.id.uuidString == outputsScreen }) { return s }
        let audience = screens.filter { $0.role == .audience }
        // A screen on real outputs before a network copy of it (NDI Side Screens).
        let physical = audience.filter { s in if case .ndi = s.output { return false }; return s.output != .none }
        let named = physical.first { s in ["side", "main"].contains { s.name.lowercased().contains($0) } }
            ?? audience.first { s in s.output != .none && ["side", "main"].contains { s.name.lowercased().contains($0) } }
        return named ?? physical.first ?? audience.first { $0.output != .none } ?? audience.first ?? screens.first
    }

    private func outputsPicker(_ screens: [ScreenConfig], shown: ScreenConfig?) -> some View {
        HStack(spacing: 4) {
            // A menu rather than a row of buttons: the inspector is narrow, and a fourth or fifth
            // screen's name ran off the edge.
            Menu {
                ForEach(screens) { s in
                    Button { outputsScreen = s.id.uuidString; outputsShowAll = false } label: {
                        if !outputsShowAll && s.id == shown?.id { Label(s.name, systemImage: "checkmark") } else { Text(s.name) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(outputsShowAll ? "All screens" : (shown?.name ?? "Screen"))
                        .font(Signal.sans(12, .semibold)).lineLimit(1)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Signal.ink)
                .padding(.horizontal, 8).frame(height: 22)
                .background(RoundedRectangle(cornerRadius: 4).fill(Signal.surfaceRaised))
                .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden)
            .help("Which screen to preview")
            Button { outputsShowAll.toggle() } label: {
                Image(systemName: outputsShowAll ? "rectangle" : "square.grid.2x2")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(outputsShowAll ? Signal.ink : Signal.inkMuted)
                    .frame(width: 24, height: 22)
                    .background(RoundedRectangle(cornerRadius: 4).fill(outputsShowAll ? Signal.accentSoft : Signal.surfaceRaised))
            }
            .buttonStyle(.plain)
            .help(outputsShowAll ? "Show one screen" : "Show every screen")
        }
    }

    private func preview(_ s: ScreenConfig, uniform: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            // In the grid every tile is the same 16:9 cell, so a wide LED does not make a row uneven.
            Group {
                if uniform {
                    Color.black.aspectRatio(16 / 9, contentMode: .fit)
                        .overlay(ScreenComposite(screenID: s.id).aspectRatio(CGFloat(s.width) / CGFloat(max(1, s.height)), contentMode: .fit))
                } else {
                    ScreenComposite(screenID: s.id).aspectRatio(CGFloat(s.width) / CGFloat(max(1, s.height)), contentMode: .fit)
                }
            }
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .overlay(RoundedRectangle(cornerRadius: 3).stroke(Brand.line))
            HStack(spacing: 4) {
                Circle().fill(s.output == .none || !live.showScreens ? Signal.inkSubtle : Signal.success).frame(width: 6, height: 6)
                Text(s.name).font(Signal.sans(12, .semibold)).lineLimit(1)
                Spacer(minLength: 0)
                Text(outputName(s)).font(Signal.mono(10)).foregroundStyle(Signal.inkSubtle).lineLimit(1)
            }
        }
    }

    private func outputName(_ s: ScreenConfig) -> String {
        switch s.output {
        case .none: "off"
        case .window: "window"
        case .display: "display"
        case .decklink(_, _, let key): key ? "fill + key" : "SDI"
        case .decklinkFillKey: "fill + key"
        case .decklinkGroup(let t): "SDI × \(t.count)"
        case .ndi(_, let alpha): alpha ? "NDI + alpha" : "NDI"
        }
    }
}


/// The screens' order, which the Outputs previews, the screen pickers and get_show follow. Set by
/// dragging previews in the All screens grid, their Move menu, or set_object's position.
@MainActor
enum ScreenOrder {
    static func move(_ id: UUID, before target: UUID) {
        Store.shared.editShow { s in
            guard let from = s.screens.firstIndex(where: { $0.id == id }) else { return }
            let sc = s.screens.remove(at: from)
            let to = s.screens.firstIndex(where: { $0.id == target }) ?? s.screens.count
            // Dragging forward drops it after the target, as a list does.
            s.screens.insert(sc, at: from <= to ? min(to + 1, s.screens.count) : to)
        }
    }

    static func move(_ id: UUID, to index: Int) {
        Store.shared.editShow { s in
            guard let from = s.screens.firstIndex(where: { $0.id == id }) else { return }
            let sc = s.screens.remove(at: from)
            s.screens.insert(sc, at: max(0, min(index, s.screens.count)))
        }
    }

    @ViewBuilder static func menu(_ id: UUID) -> some View {
        let screens = Store.shared.show.screens
        let i = screens.firstIndex { $0.id == id } ?? 0
        Button("Move to first") { move(id, to: 0) }.disabled(i == 0)
        Button("Move earlier") { move(id, to: i - 1) }.disabled(i == 0)
        Button("Move later") { move(id, to: i + 1) }.disabled(i >= screens.count - 1)
        Button("Move to last") { move(id, to: screens.count - 1) }.disabled(i >= screens.count - 1)
    }
}
