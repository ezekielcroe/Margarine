import Foundation

nonisolated enum LenientDecoding {
    /// Decodes saved preferences on top of `defaults`, one saved field at a time. A field this version
    /// doesn't know, can't read, or that is missing (added in a later version) keeps its default, so
    /// one bad or new field never resets every other preference.
    static func decode<T: Codable>(_ data: Data, over defaults: T) -> T {
        guard let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let base = try? JSONEncoder().encode(defaults),
              var merged = try? JSONSerialization.jsonObject(with: base) as? [String: Any]
        else { return defaults }
        for key in saved.keys.sorted() {
            var trial = merged
            trial[key] = saved[key]
            if decodeObject(trial, as: T.self) != nil { merged = trial }
        }
        return decodeObject(merged, as: T.self) ?? defaults
    }

    private static func decodeObject<T: Decodable>(_ object: [String: Any], as type: T.Type) -> T? {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }
}
