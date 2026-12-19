import Foundation
import Testing
import TheseusCore

struct FilePathsTests {
  let base = URL(filePath: "/Users/me/project/", directoryHint: .isDirectory)

  func target(_ link: Any) -> String? { FilePaths.target(ofLink: link, in: base)?.path }

  @Test func resolvesRelativeAbsoluteAndHomePaths() {
    #expect(FilePaths.resolve("App/Markdown.swift", in: base).path == "/Users/me/project/App/Markdown.swift")
    #expect(FilePaths.resolve("../other/a.md", in: base).path == "/Users/me/other/a.md")
    #expect(FilePaths.resolve("/tmp/a.md", in: base).path == "/tmp/a.md")
    #expect(FilePaths.resolve("~/a.md", in: base).path == NSHomeDirectory() + "/a.md")
  }

  @Test func linksDropLineSuffixesAndFragments() {
    #expect(target(URL(string: "App/Markdown.swift:42")!) == "/Users/me/project/App/Markdown.swift")
    #expect(target(URL(string: "Package.swift:12:3")!) == "/Users/me/project/Package.swift")
    #expect(target(URL(string: "notes/plan.md#L7")!) == "/Users/me/project/notes/plan.md")
    #expect(target(URL(string: "notes/my%20plan.md")!) == "/Users/me/project/notes/my plan.md")
    #expect(target("README.md") == "/Users/me/project/README.md")
    #expect(target(URL(filePath: "/tmp/a.md")) == "/tmp/a.md")
    #expect(target(URL(filePath: "/tmp/a.swift:42")) == "/tmp/a.swift")
    #expect(target(URL(filePath: "/tmp/a.swift#L12")) == "/tmp/a.swift")
  }

  @Test func linksKeepTheirPlace() {
    #expect(FilePaths.place(ofLink: URL(string: "App/Markdown.swift:42")!) == .line(42))
    #expect(FilePaths.place(ofLink: URL(string: "Package.swift:12:3")!) == .line(12))
    #expect(FilePaths.place(ofLink: URL(string: "notes/plan.md#L7")!) == .line(7))
    #expect(FilePaths.place(ofLink: URL(filePath: "/tmp/a.swift:42")) == .line(42))
    #expect(FilePaths.place(ofLink: URL(filePath: "/tmp/a.swift#L12")) == .line(12))
    #expect(FilePaths.place(ofLink: "README.md") == nil)
    #expect(FilePaths.place(ofLink: "notes/plan.md#usage") == .anchor("usage"))
    #expect(FilePaths.place(ofLink: "notes/plan.md#Line-2") == .anchor("Line-2"))
    #expect(FilePaths.place(ofLink: URL(string: "file:///tmp/plan.md#getting-started")!) == .anchor("getting-started"))
    #expect(FilePaths.place(ofLink: URL(string: "file:///tmp/Foo.swift#L12")!) == .line(12))
    #expect(FilePaths.place(ofLink: "Foo.swift#L12") == .line(12))
  }

  @Test func escapedHashesStayInTheName() {
    #expect(target(URL(string: "file:///tmp/project/a%23b.txt")!) == "/tmp/project/a#b.txt")
    #expect(target(URL(string: "file:///tmp/project/a%23b.txt#L3")!) == "/tmp/project/a#b.txt")
    #expect(FilePaths.place(ofLink: URL(string: "file:///tmp/project/a%23b.txt#L3")!) == .line(3))
    #expect(target("a%23b.txt") == "/Users/me/project/a#b.txt")
    #expect(target("a%23b.txt#L3") == "/Users/me/project/a#b.txt")
    #expect(FilePaths.place(ofLink: "a%23b.txt") == nil)
  }

  @Test func webAndMailLinksAreLeftAlone() {
    #expect(target(URL(string: "https://example.com/a.md")!) == nil)
    #expect(target(URL(string: "mailto:someone@example.com")!) == nil)
    #expect(target(URL(string: "#L7")!) == nil)
  }

  @Test func aMissingPathIsFoundInOneSubfolder() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: root) } }

    for file in ["Sub/App/Files/Bar.swift", "Engine/Shared.swift", "Other/Shared.swift"] {
      try FileManager.default.createDirectory(at: root.appending(path: file).deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data().write(to: root.appending(path: file))
    }

    #expect(FilePaths.inSubfolder(root.appending(path: "App/Files/Bar.swift"), of: root)?.path == root.appending(path: "Sub/App/Files/Bar.swift").path)
    #expect(FilePaths.inSubfolder(root.appending(path: "Shared.swift"), of: root) == nil)
    #expect(FilePaths.inSubfolder(URL(filePath: "/tmp/Bar.swift"), of: root) == nil)
  }
}
