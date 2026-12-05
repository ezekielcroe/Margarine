import Foundation

/// FolderScanner (reading order, what is skipped), DocumentLoader (text decoding) and the folder
/// boundary for files the reader page may load.
@MainActor func runFolderTests() {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appending(path: "margarine-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? fm.removeItem(at: root) }

    func write(_ path: String, _ text: String = "# x") {
        let url = root.appending(path: path)
        try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(text.utf8).write(to: url)
    }
    for path in ["b.md", "a 10.md", "a 2.md", "README.md", "sub/x.markdown", "node_modules/pkg/readme.md",
                 ".hidden/z.md", "img/cat.png", "notes.txt", "empty/notes.txt", ".obsidian/app.json"] {
        write(path)
    }

    // Scanning
    let tree = FolderScanner.scan(root: root)
    check(tree.documents == ["README.md", "a 2.md", "a 10.md", "b.md", "sub/x.markdown"],
          "reading order: README first, natural sort, subfolders in place: \(tree.documents)")
    check(tree.assets == ["img/cat.png"], "assets: \(tree.assets)")
    check(tree.hasObsidian, "an .obsidian folder is noticed")
    check(!tree.nodes.contains { $0.id == "empty" || $0.id == "img" }, "folders without documents are left out of the tree")
    check(tree.nodes.first { $0.id == "sub" }?.children?.map(\.id) == ["sub/x.markdown"], "subfolder node")
    check(FolderScanner.title(forFileName: "a 2.md") == "a 2" && FolderScanner.title(forFileName: "x.markdown") == "x", "file titles")
    check(FolderScanner.title(forFileName: "photo.png") == "photo.png", "non-Markdown names are kept whole")

    // What to open when the open document has gone
    let order = ["a.md", "b.md", "c.md", "d.md"]
    check(FolderScanner.replacement(for: "b.md", previousOrder: order, remaining: ["a.md", "c.md", "d.md"]) == "c.md",
          "the next document is offered")
    check(FolderScanner.replacement(for: "b.md", previousOrder: order, remaining: ["a.md", "d.md"]) == "d.md",
          "documents that went too are skipped")
    check(FolderScanner.replacement(for: "d.md", previousOrder: order, remaining: ["a.md", "b.md"]) == "b.md",
          "the last document falls back to the nearest one before it")
    check(FolderScanner.replacement(for: "b.md", previousOrder: order, remaining: ["b2.md"]) == "b2.md",
          "a renamed-only folder offers what is there")
    check(FolderScanner.replacement(for: "b.md", previousOrder: order, remaining: []) == nil, "an empty folder offers nothing")

    // Decoding
    func read(_ bytes: [UInt8]) -> String {
        let url = root.appending(path: "enc-\(UUID().uuidString).md")
        try! Data(bytes).write(to: url)
        return try! DocumentLoader.readText(at: url)
    }
    check(read(Array("café ✓".utf8)) == "café ✓", "UTF-8")
    check(read([0xEF, 0xBB, 0xBF] + Array("hi".utf8)).hasSuffix("hi"), "UTF-8 with a byte-order mark")
    check(read([0xFF, 0xFE, 0x68, 0x00, 0x69, 0x00]) == "hi", "UTF-16 with a byte-order mark")
    check(read([0x63, 0x61, 0x66, 0xE9]) == "café", "Latin-1 / Windows-1252 text: \(read([0x63, 0x61, 0x66, 0xE9]))")
    check(read([0x93, 0x51, 0x94]) == "“Q”", "Windows-1252 curly quotes")
    check(read([0x68, 0x00, 0xE9, 0x00]) == "hé", "UTF-16 without a byte-order mark")
    check(read([0x00, 0x68, 0x00, 0xE9]) == "hé", "UTF-16 big-endian without a byte-order mark")

    // The folder boundary for margarine://folder/ requests
    let inside = FolderAccess.file(atRelativePath: "/sub/x.markdown", in: root)
    check(inside?.lastPathComponent == "x.markdown", "a file inside the folder")
    check(FolderAccess.file(atRelativePath: "/../secret.md", in: root) == nil, "parent traversal is refused")
    check(FolderAccess.file(atRelativePath: "/sub/../../secret.md", in: root) == nil, "traversal through a subfolder is refused")
    check(FolderAccess.file(atRelativePath: "/", in: root) == nil, "the folder itself is refused")
    let sibling = root.deletingLastPathComponent().appending(path: root.lastPathComponent + "-other/x.md")
    check(FolderAccess.file(atRelativePath: "/../\(sibling.deletingLastPathComponent().lastPathComponent)/x.md", in: root) == nil,
          "a sibling folder whose name starts with this one's is refused")
}
