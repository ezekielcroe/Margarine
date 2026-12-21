import Foundation

/// Adds up time spent reading, from the signs that someone is: a page turned, the text scrolled.
/// A long silence is a book left open, so only its first few minutes are added.
nonisolated struct ReadingClock {
    /// Longer than most people spend on one page.
    static let longestPage: TimeInterval = 180

    private var last: Date?

    /// A sign of reading: the seconds since the one before.
    mutating func tick(at now: Date = .now) -> TimeInterval {
        defer { last = now }
        guard let last else { return 0 }
        return min(max(0, now.timeIntervalSince(last)), Self.longestPage)
    }

    /// Reading stops (the app or the book is left): the last stretch.
    mutating func stop(at now: Date = .now) -> TimeInterval {
        let seconds = tick(at: now)
        last = nil
        return seconds
    }
}
