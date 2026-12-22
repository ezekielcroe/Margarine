import Foundation

/// What stands on a folder's shelf (`ShelfList`) and how big each spine is (`SpineSize`).
@MainActor func runShelfTests() {
    func file(_ path: String, _ length: Int = 100) -> DocNode {
        DocNode(id: path, name: (path as NSString).lastPathComponent, isFolder: false, length: length)
    }
    func folder(_ path: String, _ children: [DocNode]) -> DocNode {
        DocNode(id: path, name: (path as NSString).lastPathComponent, isFolder: true, children: children)
    }

    let nodes = [
        file("01 Start.md", 400),
        folder("02 Reading", [file("02 Reading/a.md"), file("02 Reading/b.md")]),
        file("03 Notes.md"),
        folder("Deep", [folder("Deep/Inner", [file("Deep/Inner/c.md")])]),
        folder("Novel.epub", [file("Novel.epub/ch1.xhtml"), file("Novel.epub/ch2.xhtml")]),
    ]
    let list = ShelfList(nodes: nodes)
    check(list.items.map(\.title) == ["Start", "Reading", "a", "b", "Notes", "Inner", "c", "Novel"], "shelf order: \(list.items.map(\.title))")
    check(list.items.map(\.kind) == [.document, .divider, .document, .document, .document, .divider, .document, .book], "shelf kinds")
    check(list.items.filter(\.isApart).map(\.title) == ["Notes", "Novel"], "what follows a subfolder stands apart")
    check(list.documents == 5 && list.books == 1 && list.summary == "5 documents, 1 book", "a book's chapters aren't documents: \(list.summary)")
    check(list.items.first?.length == 400, "a file's length reaches its spine")
    check(Set(list.items.map(\.id)).count == list.items.count, "every item has its own identity")

    check(list.item(holding: "02 Reading/b.md")?.title == "b", "a document finds its spine")
    check(list.item(holding: "Novel.epub/ch2.xhtml")?.title == "Novel", "a chapter finds its book")
    check(list.item(holding: "gone.md") == nil, "a missing document finds nothing")

    // A book listed without being opened looks the same as one that was.
    let unopened = ShelfList(nodes: nodes.dropLast() + [file("Novel.epub")])
    check(unopened.items.map(\.id) == list.items.map(\.id) && unopened.books == 1, "a book needn't be opened to be listed")

    let long = ShelfList(nodes: (0..<30).map { file("\($0)x.md") }, limit: 20)
    check(long.items.count == 20 && long.left == 10 && long.documents == 30, "the shelf stops at its limit: \(long.items.count), \(long.left)")
    check(ShelfList(nodes: []).summary == "Empty", "an empty folder")
    check((try? JSONDecoder().decode(ShelfList.self, from: JSONEncoder().encode(list))) == list, "a shelf survives being saved")

    let short = SpineSize(title: "Ideas", length: 200), thick = SpineSize(title: "Ideas", length: 15_000)
    check(short.width == 25 && short.lines == 1, "a short document is slim: \(short)")
    check(thick.width > short.width && thick.height == short.height, "a longer one is thicker, not taller")
    check(SpineSize(title: "A title of some length", length: 0).lines == 2, "a long title gets a second line")
    check(SpineSize(title: "Huge", length: 9_000_000).width == 50, "thickness has an end")
    check((0..<200).allSatisfy { (118...SpineSize.tallest).contains(SpineSize(title: "t\($0)", length: 50).height) }, "heights stay on the shelf")
}
