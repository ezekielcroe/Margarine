import Foundation

@MainActor func runReadingSpanTests() {
    func near(_ a: Double?, _ b: Double) -> Bool { a.map { abs($0 - b) < 0.0001 } ?? false }

    let span = ReadingSpan(paths: ["a", "b", "c"], lengths: ["a": 100, "b": 300, "c": 600])
    check(near(span.overall(at: "a", progress: 0), 0), "the first document starts at 0")
    check(near(span.overall(at: "b", progress: 0), 0.1), "a document starts after the lengths before it")
    check(near(span.overall(at: "b", progress: 0.5), 0.25), "progress in a document moves by its own length")
    check(near(span.overall(at: "c", progress: 1), 1), "the end of the last document is the end")
    check(near(span.overall(at: "c", progress: 7), 1), "progress past the end stays at the end")
    check(span.overall(at: "z", progress: 0) == nil, "a document outside the span has no place in it")

    check(span.place(at: 0) == .init(path: "a", progress: 0), "0 is the start of the first document")
    check(span.place(at: 0.25)?.path == "b" && near(span.place(at: 0.25)?.progress, 0.5), "a point falls in its document")
    check(span.place(at: 0.1)?.path == "b", "a boundary belongs to the document that starts there")
    check(span.place(at: 1)?.path == "c" && near(span.place(at: 1)?.progress, 1), "1 is the end of the last document")
    check(span.place(at: -3)?.path == "a" && span.place(at: 9)?.path == "c", "points outside are brought in")

    let unknown = ReadingSpan(paths: ["a", "b"], lengths: ["a": 500])
    check(near(unknown.overall(at: "b", progress: 0), 0.5), "an unknown length counts as an average one")
    check(near(ReadingSpan(paths: ["a", "b"], lengths: [:]).overall(at: "b", progress: 0), 0.5), "no lengths: equal shares")
    let empty = ReadingSpan(paths: ["a", "b"], lengths: ["a": 0, "b": 0])
    check(empty.place(at: 0.75)?.path == "b", "empty files still take up room")
    check(ReadingSpan(paths: [], lengths: [:]).place(at: 0.5) == nil, "nothing to read has no places")
}
