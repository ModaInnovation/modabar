import Foundation

/// Condition-based polling utilities that replace fixed magic sleeps across
/// menu bar reveal, drag, and organizer flows.
enum InteractionEngine {
    /// Polls `condition` until it returns `true`, `timeout` expires, or the task is cancelled.
    /// Returns `true` when `condition` became satisfied before timeout.
    @discardableResult
    static func waitUntil(
        timeout: Duration,
        pollInterval: Duration = .milliseconds(25),
        initialDelay: Duration = .zero,
        condition: @escaping @Sendable () async -> Bool
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        if initialDelay > .zero {
            try? await Task.sleep(for: initialDelay)
            guard !Task.isCancelled else { return false }
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !Task.isCancelled {
            if await condition() {
                return true
            }
            let now = clock.now
            guard now < deadline else { return false }
            let remaining = now.duration(to: deadline)
            let step = min(pollInterval, remaining)
            guard step > .zero else { return false }
            try? await Task.sleep(for: step)
        }
        return false
    }

    /// MainActor-friendly overload for reading UI/AppKit frames directly without hopping threads.
    @MainActor
    @discardableResult
    static func waitUntilOnMain(
        timeout: Duration,
        pollInterval: Duration = .milliseconds(25),
        initialDelay: Duration = .zero,
        condition: () -> Bool
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        if initialDelay > .zero {
            try? await Task.sleep(for: initialDelay)
            guard !Task.isCancelled else { return false }
        }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while !Task.isCancelled {
            if condition() {
                return true
            }
            let now = clock.now
            guard now < deadline else { return false }
            let remaining = now.duration(to: deadline)
            let step = min(pollInterval, remaining)
            guard step > .zero else { return false }
            try? await Task.sleep(for: step)
        }
        return false
    }

    /// Polls `read` until the value stabilizes for `requiredMatches` consecutive non-nil samples,
    /// or returns the latest value when `timeout` expires.
    @MainActor
    static func waitUntilStable<Value: Equatable>(
        timeout: Duration,
        pollInterval: Duration = .milliseconds(30),
        initialDelay: Duration = .zero,
        requiredMatches: Int = 2,
        read: () -> Value?
    ) async -> Value? {
        guard !Task.isCancelled else { return nil }
        if initialDelay > .zero {
            try? await Task.sleep(for: initialDelay)
            guard !Task.isCancelled else { return nil }
        }
        let targetMatches = max(1, requiredMatches)
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        var lastValue: Value?
        var matchCount = 0

        while !Task.isCancelled {
            if let current = read() {
                if current == lastValue {
                    matchCount += 1
                } else {
                    lastValue = current
                    matchCount = 1
                }
                if matchCount >= targetMatches {
                    return current
                }
            } else {
                matchCount = 0
            }
            let now = clock.now
            guard now < deadline else { return lastValue }
            let remaining = now.duration(to: deadline)
            let step = min(pollInterval, remaining)
            guard step > .zero else { return lastValue }
            try? await Task.sleep(for: step)
        }
        return lastValue
    }
}
