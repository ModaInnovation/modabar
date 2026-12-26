import Foundation

enum LiveReadingsRefresh {
    static let liveInterval: Duration = .seconds(1)
    static let settledInterval: Duration = .seconds(3)
    static let settledAfterUnchangedSamples = 2

    static func shouldContinue(panelVisible: Bool, mode: FloatingBarMode) -> Bool {
        panelVisible && mode == .icons
    }

    static func interval(unchangedStreak: Int) -> Duration {
        unchangedStreak >= settledAfterUnchangedSamples ? settledInterval : liveInterval
    }

    static func visibleTargets(_ entries: [MenuEntry]) -> [MenuEntry] {
        entries.filter { !$0.omitted && ($0.reading != nil || $0.metric != nil) }
    }

    static func unchangedStreak(previous: Int, before: [UUID: LiveReading], after: [UUID: LiveReading]) -> Int {
        before == after ? previous + 1 : 0
    }
}
