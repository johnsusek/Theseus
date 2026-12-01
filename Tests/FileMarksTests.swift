import Foundation
import Testing

struct FileMarksTests {
  let root = URL(filePath: "/Users/me/project", directoryHint: .isDirectory)

  @Test func changedFilesMarkTheirFoldersUpToTheRoot() {
    let marked = markedPaths(["/Users/me/project/App/Files/Tree.swift", "/Users/me/project/README.md", "/Users/me/other/Notes.md"], root: root)

    #expect(marked == ["/Users/me/project/App/Files/Tree.swift", "/Users/me/project/App/Files", "/Users/me/project/App", "/Users/me/project/README.md"])
  }

  @Test func ignoredFoldersCoverEverythingInside() {
    let ignored = ignoredPaths("build/\0.env\0App/cache.db\0", root: root)

    #expect(ignored == ["/Users/me/project/build", "/Users/me/project/.env", "/Users/me/project/App/cache.db"])
    #expect(isIgnored("/Users/me/project/build/Debug/Theseus.app", in: ignored, root: "/Users/me/project"))
    #expect(isIgnored("/Users/me/project/App/cache.db", in: ignored, root: "/Users/me/project"))
    #expect(!isIgnored("/Users/me/project/App/Tree.swift", in: ignored, root: "/Users/me/project"))
  }

  @Test func uncommittedPathsTakeOffThePrefixAndSkipRenameOrigins() {
    let output = " M Theseus/App/Tree.swift\0R  Theseus/New.swift\0Theseus/Old.swift\0?? Theseus/notes/a.md\0 M Engine/Other.swift\0"
    let paths = uncommittedPaths(output, prefix: "Theseus/", root: root)

    #expect(paths == ["/Users/me/project/App/Tree.swift", "/Users/me/project/New.swift", "/Users/me/project/notes/a.md"])
  }

  @Test func searchKeepsMatchingFilesTheirFoldersAndMatchingFoldersWhole() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).standardizedFileURL
    defer { try? FileManager.default.removeItem(at: base) }

    for path in ["App/Login/View.swift", "App/Model.swift", "Docs/login.md", "build/Login.o", ".git/login"] {
      let file = base.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: file)
    }

    let found = matchingPaths("login", root: base, ignored: [base.appending(path: "build").path], skipped: [".git"])

    #expect(found == Set(["App", "App/Login", "App/Login/View.swift", "Docs", "Docs/login.md"].map { base.appending(path: $0).path }))
  }
}
