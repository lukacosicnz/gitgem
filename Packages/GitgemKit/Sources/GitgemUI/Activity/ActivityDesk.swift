import AppKit
import GitgemDesign
import GitgemModel
import Observation

/// What the user chose on the Activity page. It is still there when they come back from another page.
@Observable
final class ActivityDesk {
    var span = ActivitySpan.today
    /// nil: all agents.
    var agent: String?
    var selected: AgentSession.ID?

    static let of = PerModel { ActivityDesk() }
}

/// Times of day the way this Mac writes them.
enum Clock {
    static func text(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    /// "3 pm", or "15:00" where nobody says it like that.
    static func label(_ tick: ActivityAxis.Tick) -> String {
        if tick.isDay { return tick.date.formatted(.dateTime.weekday(.abbreviated)) }
        let hour = tick.date.formatted(.dateTime.hour())
        return tick.hasMinutes || !hour.contains(where: \.isLetter) ? text(tick.date) : hour
    }

    /// Room for any time in a list, with a little space before it.
    static let width: CGFloat = {
        let widest = Calendar.current.date(bySettingHour: 22, minute: 58, second: 0, of: .now) ?? .now
        return size(of: text(widest), Metrics.small) + 5
    }()
    static func size(of tick: ActivityAxis.Tick) -> CGFloat { size(of: label(tick), Metrics.tiny) }
    private static func size(of text: String, _ size: CGFloat) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)]).width.rounded(.up)
    }
}

extension AgentSession {
    var glyph: Glyph {
        switch landed {
        case .trunk: .trunk
        case .branch: .branch
        case .worktree: .worktree
        case .merged: .merged
        }
    }
    /// It is where it shouldn't be, and there is still time to do something about it.
    var canMove: Bool { breaksRule && !isPushed }
    /// "13:05 – 14:06"
    var times: String { Clock.text(start) + " – " + (isRunning ? "now" : Clock.text(end)) }
    /// For tooltips.
    var summary: String { "\(title)\n\(agent), \(times)" }
}
