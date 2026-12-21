import Foundation

/// Documents read one after another as a single length: a book's chapters, or a folder's Markdown
/// files. Says how far through the whole a place is, and which document a point along it falls in.
///
/// Documents weigh as much as their text is long, so a two-page foreword doesn't move the reader as
/// far as a long chapter. Lengths are file sizes, known without opening anything.
nonisolated struct ReadingSpan: Equatable, Sendable {
    struct Place: Equatable, Sendable {
        var path: String
        /// How far through that document, 0...1.
        var progress: Double
    }

    let paths: [String]
    /// Where each document starts, 0..<1, and a closing 1.
    private let starts: [Double]
    private let indexes: [String: Int]

    /// A document without a known length (a book still in iCloud) is taken to be an average one.
    init(paths: [String], lengths: [String: Int]) {
        self.paths = paths
        let known = paths.compactMap { lengths[$0] }
        let average = known.isEmpty ? 1 : max(1, known.reduce(0, +) / known.count)
        let weights = paths.map { Double(max(1, lengths[$0] ?? average)) }
        let total = weights.reduce(0, +)
        var starts: [Double] = []
        var sum = 0.0
        for weight in weights {
            starts.append(sum / total)
            sum += weight
        }
        self.starts = starts + [1]
        indexes = Dictionary(paths.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
    }

    /// How far through the whole a place in one document is, 0...1.
    func overall(at path: String, progress: Double) -> Double? {
        guard let i = indexes[path] else { return nil }
        return starts[i] + (starts[i + 1] - starts[i]) * min(max(progress, 0), 1)
    }

    /// The document at a point along the whole, and how far through it the point is.
    func place(at overall: Double) -> Place? {
        guard !paths.isEmpty else { return nil }
        let point = min(max(overall, 0), 1)
        let i = min(starts.lastIndex { $0 <= point } ?? 0, paths.count - 1)
        let length = starts[i + 1] - starts[i]
        return Place(path: paths[i], progress: length > 0 ? min((point - starts[i]) / length, 1) : 0)
    }
}
