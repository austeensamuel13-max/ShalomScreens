import Foundation

/// Matches incoming triggers against the show's control mappings.
@MainActor
enum ControlRouter {
    /// Performs every enabled mapping whose trigger matches. Returns whether
    /// anything matched.
    @discardableResult
    static func handle(_ trigger: ControlTrigger, source: String) -> Bool {
        let hits = Store.shared.show.mappings.filter { $0.enabled && matches($0.trigger, trigger) }
        for m in hits { Live.shared.perform(m.action, source: source) }
        return !hits.isEmpty
    }

    /// Whether a mapping's trigger accepts an incoming one. A nil channel is
    /// any channel; a CC mapping with no value accepts any value above zero.
    nonisolated static func matches(_ mapping: ControlTrigger, _ incoming: ControlTrigger) -> Bool {
        switch (mapping, incoming) {
        case let (.midiNote(mc, mn), .midiNote(ic, inote)):
            return mn == inote && channel(mc, ic)
        case let (.midiCC(mc, mcc, mv), .midiCC(ic, icc, iv)):
            guard mcc == icc, channel(mc, ic) else { return false }
            if let mv { return mv == iv }
            return (iv ?? 1) > 0
        case let (.midiProgram(mc, mp), .midiProgram(ic, ip)):
            return mp == ip && channel(mc, ic)
        case let (.rossGPI(a), .rossGPI(b)):
            return a == b
        case let (.rossCC(ab, an), .rossCC(bb, bn)):
            return ab == bb && an == bn
        case let (.text(a), .text(b)):
            return normalized(a) == normalized(b) && !normalized(a).isEmpty
        case let (.osc(a), .osc(b)):
            return a == b
        default:
            return false
        }
    }

    nonisolated private static func channel(_ mapping: Int?, _ incoming: Int?) -> Bool {
        guard let mapping else { return true }
        return mapping == incoming
    }

    nonisolated private static func normalized(_ s: String) -> String {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
