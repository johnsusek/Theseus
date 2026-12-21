import Foundation
import Testing
import TheseusCore

struct FileMarksTests {
  let root = URL(filePath: "/Users/me/project", directoryHint: .isDirectory)

  @Test func changedFilesMarkTheirFoldersUpToTheRoot() {
    let marked = markedPaths(["/Users/me/project/App/Files/Tree.swift": .added, "/Users/me/project/App/Main.swift": .deleted, "/Users/me/project/README.md": .renamed, "/Users/me/other/Notes.md": .added], root: root)

    #expect(marked == ["/Users/me/project/App/Files/Tree.swift": .added, "/Users/me/project/App/Files": .added, "/Users/me/project/App/Main.swift": .deleted, "/Users/me/project/App": .modified, "/Users/me/project/README.md": .renamed])
  }

  @Test func ignoredFoldersCoverEverythingInside() {
    let ignored = ignoredPaths("build/\0.env\0App/cache.db\0", root: root)

    #expect(ignored == ["/Users/me/project/build", "/Users/me/project/.env", "/Users/me/project/App/cache.db"])
    #expect(isIgnored("/Users/me/project/build/Debug/Theseus.app", isFolder: true, in: ignored, rules: [], root: "/Users/me/project"))
    #expect(isIgnored("/Users/me/project/App/cache.db", isFolder: false, in: ignored, rules: [], root: "/Users/me/project"))
    #expect(!isIgnored("/Users/me/project/App/Tree.swift", isFolder: false, in: ignored, rules: [], root: "/Users/me/project"))
  }

  @Test func ignoreFileDecidesWhatIsDimmed() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).standardizedFileURL
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    try "!notes/\n*.log\n".write(to: base.appending(path: ".ignore"), atomically: true, encoding: .utf8)
    let rules = ignoreRules(root: base)
    let ignored = Set(["notes", "build"].map { base.appending(path: $0).path })
    let dimmed = { (path: String, isFolder: Bool) in isIgnored(base.appending(path: path).path, isFolder: isFolder, in: ignored, rules: rules, root: base.path) }

    #expect(!dimmed("notes", true))
    #expect(!dimmed("notes/brief.md", false))
    #expect(dimmed("build/brief.o", false))
    #expect(dimmed("App/run.log", false))
    #expect(!dimmed("App/brief.swift", false))
  }

  @Test func uncommittedPathsTakeOffThePrefixAndSkipRenameOrigins() {
    let output = " M Theseus/App/Tree.swift\0R  Theseus/New.swift\0Theseus/Old.swift\0?? Theseus/notes/a.md\0A  Theseus/b.md\0 D Theseus/c.md\0 M Engine/Other.swift\0"
    let paths = uncommittedPaths(output, prefix: "Theseus/", root: root)

    #expect(paths == ["/Users/me/project/App/Tree.swift": .modified, "/Users/me/project/New.swift": .renamed, "/Users/me/project/notes/a.md": .added, "/Users/me/project/b.md": .added, "/Users/me/project/c.md": .deleted])
  }

  @Test func searchKeepsMatchingFilesTheirFoldersAndMatchingFoldersWholeAndLeavesOutIgnored() async throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).standardizedFileURL
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

    for path in ["App/Login/View.swift", "App/Model.swift", "Docs/login.md", "build/Login.o", ".git/login"] {
      let file = base.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: file)
    }

    let found = await matchingPaths("login", root: base, ignored: [base.appending(path: "build").path])

    #expect(found == Set(["App", "App/Login", "App/Login/View.swift", "Docs", "Docs/login.md"].map { base.appending(path: $0).path }))
  }

  @Test func flatFileSearchListsMatchingFilesOnlyWithNameStartsFirst() async throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).standardizedFileURL
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

    for path in ["App/Login/View.swift", "App/Deep/Nested/Login.swift", "Docs/old-login.md", "build/Login.o", ".git/login"] {
      let file = base.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: file)
    }

    let found = await matchingFiles("login", root: base, ignored: [base.appending(path: "build").path])

    #expect(found.map(\.standardizedFileURL.path) == ["App/Deep/Nested/Login.swift", "Docs/old-login.md"].map { base.appending(path: $0).path })
  }

  @Test func fileSearchMatchesEveryWordAcrossSeparatorsAndRanksWordStartsFirst() async throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).standardizedFileURL
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

    for path in ["notes/code-review-blah.md", "App/FileSearch.swift", "App/Research.swift", "App/encode.txt"] {
      let file = base.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: file)
    }

    for query in ["code review", "review code", "code-rev", "Code_Review.md"] {
      let found = await matchingFiles(query, root: base, ignored: [])
      #expect(found.map(\.lastPathComponent) == ["code-review-blah.md"], "\(query)")
    }

    let search = await matchingFiles("search", root: base, ignored: [])
    #expect(search.map(\.lastPathComponent) == ["FileSearch.swift", "Research.swift"])

    let paths = await matchingPaths("code review", root: base, ignored: [])
    #expect(paths == Set(["notes", "notes/code-review-blah.md"].map { base.appending(path: $0).path }))

    let separatorsOnly = await matchingFiles(" - ", root: base, ignored: [])
    #expect(separatorsOnly.isEmpty)
  }

  @Test @MainActor func cancelledFileSearchesReturnNoMatches() async throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).standardizedFileURL
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    try Data().write(to: base.appending(path: "login.swift"))

    let search = Task {
      let paths = await matchingPaths("login", root: base, ignored: [])
      let files = await matchingFiles("login", root: base, ignored: [])
      return (paths, files)
    }
    search.cancel()

    let (paths, files) = await search.value
    #expect(paths.isEmpty)
    #expect(files.isEmpty)
  }

  @Test func ignoreFileBringsBackGitIgnoredFoldersAndLeavesOutMore() async throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).standardizedFileURL
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

    for path in ["notes/brief.md", "notes/old/brief.log", "build/brief.o", "App/brief.swift", "App/brief.log"] {
      let file = base.appending(path: path)
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: file)
    }

    try "# searchable notes\n!notes/\n*.log\n".write(to: base.appending(path: ".ignore"), atomically: true, encoding: .utf8)
    let found = await matchingPaths("brief", root: base, skipped: [], ignored: Set(["notes", "build"].map { base.appending(path: $0).path }))

    #expect(found == Set(["notes", "notes/brief.md", "App", "App/brief.swift"].map { base.appending(path: $0).path }))
  }

  @Test func ignorePatternsFollowGitignore() throws {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: base) } }

    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    try "/top\nnotes/\ndocs/**/draft.md\nv[0-9].txt\n".write(to: base.appending(path: ".ignore"), atomically: true, encoding: .utf8)
    let rules = ignoreRules(root: base)
    let covered = { (path: String, isFolder: Bool) in rules.contains { $0.matches(path, isFolder: isFolder) } }

    #expect(covered("top", false))
    #expect(!covered("App/top", false))
    #expect(covered("App/notes", true))
    #expect(!covered("App/notes", false))
    #expect(covered("docs/draft.md", false))
    #expect(covered("docs/a/b/draft.md", false))
    #expect(!covered("other/draft.md", false))
    #expect(covered("App/v2.txt", false))
    #expect(!covered("App/vx.txt", false))
  }
}
