import Foundation

/// Saved preferences survive app updates: LenientDecoding.
@MainActor func runSettingsTests() {
    struct Prefs: Codable, Equatable {
        enum Mode: String, Codable { case scroll, paged }
        var size: Double = 19
        var mode: Mode = .scroll
        var justify = false
    }
    let defaults = Prefs()
    func decode(_ json: String) -> Prefs { LenientDecoding.decode(Data(json.utf8), over: defaults) }

    check(decode(#"{"size":22,"mode":"paged","justify":true}"#) == Prefs(size: 22, mode: .paged, justify: true), "everything saved is kept")
    check(decode(#"{"size":22}"#) == Prefs(size: 22), "a field added later takes its default, the rest are kept")
    check(decode(#"{"size":22,"mode":"sideways"}"#) == Prefs(size: 22), "an unreadable value falls back alone")
    check(decode(#"{"size":22,"retired":1}"#) == Prefs(size: 22), "a field this version doesn't know is ignored")
    check(decode("not json") == defaults, "garbage gives the defaults")
}
