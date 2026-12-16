import Foundation

/// Live words inside any text: a clock, the date, a timer. Written in braces as
/// text tokens: {time}, {time:seconds}, {date}, {timer:Countdown}. Message templates use braces for the
/// operator's own fields too; those are any name that isn't one of these.
@MainActor
enum TextTokens {
    static let names = ["time", "time:seconds", "date", "day"]

    /// A live token, or a timer by name ({timer:Walk in}).
    static func isLive(_ token: String) -> Bool {
        let t = token.lowercased()
        return names.contains(t) || t.hasPrefix("timer:")
    }

    /// Whether the words change on their own, once a second.
    static func ticks(_ s: String) -> Bool {
        guard s.contains("{") else { return false }
        return matches(s).contains { isLive($0) }
    }

    static func fill(_ s: String, now: Date = Date()) -> String {
        guard s.contains("{") else { return s }
        var out = s
        for tok in matches(s) where isLive(tok) {
            out = out.replacingOccurrences(of: "{\(tok)}", with: value(tok, now: now))
        }
        return out
    }

    private static func value(_ tok: String, now: Date) -> String {
        let t = tok.lowercased()
        switch t {
        case "time": return time.string(from: now)
        case "time:seconds": return timeSeconds.string(from: now)
        case "date": return date.string(from: now)
        case "day": return day.string(from: now)
        default:
            let name = String(tok.dropFirst("timer:".count)).trimmingCharacters(in: .whitespaces)
            guard let def = Store.shared.show.timers.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return "--:--" }
            return Live.format(seconds: Live.shared.timerValue(def, at: now))
        }
    }

    private static func matches(_ s: String) -> [String] {
        let ns = s as NSString
        return re.matches(in: s, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    private static let re = try! NSRegularExpression(pattern: "\\{([^}]+)\\}")
    private static let time: DateFormatter = { let f = DateFormatter(); f.dateFormat = "h:mm"; return f }()
    private static let timeSeconds: DateFormatter = { let f = DateFormatter(); f.dateFormat = "h:mm:ss"; return f }()
    private static let date: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEEE, MMMM d"; return f }()
    private static let day: DateFormatter = { let f = DateFormatter(); f.dateFormat = "EEEE"; return f }()
}

extension Live {
    /// A timer's value at a given moment (`timerValue` reads `now`; the video outputs draw at their own time).
    func timerValue(_ def: TimerDef, at now: Date) -> Double {
        let run = timers[def.id] ?? TimerRun()
        var counted = run.banked
        if run.running, let s = run.startedAt { counted += now.timeIntervalSince(s) }
        switch def.kind {
        case .elapsed: return counted
        case .countdown:
            let left = def.duration - counted
            return def.allowsOverrun ? left : max(0, left)
        case .countdownToTime:
            let cal = Calendar.current
            let parts = cal.dateComponents([.hour, .minute, .second], from: def.target)
            let target = cal.nextDate(after: now.addingTimeInterval(-43_200), matching: parts, matchingPolicy: .nextTime) ?? def.target
            let left = target.timeIntervalSince(now)
            return def.allowsOverrun ? left : max(0, left)
        case .toNextService:
            guard let target = run.target ?? ServiceTime.next(after: now, in: Store.shared.show.serviceTimes) else { return 0 }
            let left = target.timeIntervalSince(now)
            return def.allowsOverrun ? left : max(0, left)
        }
    }

    /// For a next-service countdown, the service it counts to from now; nil for any other timer.
    func nextServiceTarget(_ id: UUID) -> Date? {
        guard Store.shared.show.timers.first(where: { $0.id == id })?.kind == .toNextService else { return nil }
        return ServiceTime.next(after: Date(), in: Store.shared.show.serviceTimes)
    }
}
