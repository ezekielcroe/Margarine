import Foundation

@MainActor func runReadingClockTests() {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

    var clock = ReadingClock()
    check(clock.tick(at: at(0)) == 0, "reading starts with no time read")
    check(clock.tick(at: at(40)) == 40, "a page adds the time spent on it")
    check(clock.tick(at: at(4_000)) == ReadingClock.longestPage, "a book left open adds only a few minutes")
    check(clock.stop(at: at(4_010)) == 10, "stopping adds the last stretch")
    check(clock.tick(at: at(9_000)) == 0, "time away from the book is not reading")
    check(clock.tick(at: at(8_000)) == 0, "a clock set back never takes time away")
}
