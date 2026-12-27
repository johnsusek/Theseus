@testable import ClaudeWorkspace
import Foundation
import Testing

struct WrittenFileTests {
  @Test func onlyWriteSavesAWholeFile() {
    #expect(WrittenFile.all(name: "Write", input: ["file_path": "/a/Main.swift"]) == [WrittenFile(path: "/a/Main.swift", isWhole: true)])
    #expect(WrittenFile.all(name: "Edit", input: ["file_path": "/a/Main.swift"]) == [WrittenFile(path: "/a/Main.swift", isWhole: false)])
    #expect(WrittenFile.all(name: "NotebookEdit", input: ["notebook_path": "/a/b.ipynb"]) == [WrittenFile(path: "/a/b.ipynb", isWhole: false)])
    #expect(WrittenFile.all(name: "Read", input: ["file_path": "/a/Main.swift"]).isEmpty)
    #expect(WrittenFile.all(name: "Bash", input: ["command": "touch /a/Main.swift"]).isEmpty)
  }

  @Test func aRelativePathInAWorktreeNamesNoFile() {
    let project = URL(filePath: "/a/project", directoryHint: .isDirectory)
    let worktree = project.appending(path: ".claude/worktrees/fix", directoryHint: .isDirectory)
    let relative = WrittenFile(path: "Applet/Main.swift", isWhole: true)

    #expect(relative.url(in: project)?.path == "/a/project/Applet/Main.swift")
    #expect(relative.url(in: worktree) == nil)
    #expect(WrittenFile(path: "/b/Main.swift", isWhole: true).url(in: worktree)?.path == "/b/Main.swift")
  }

  @Test func txtNamesEachFileItsHeadersChange() {
    let spec = [
      "@@ write My Applet/Main.swift", "struct Main {}", #"\@@ write escaped.swift"#,
      "@@ a.swift swap", "old", "@@ with", "new", "@@ swap", "x",
      "@@ b.swift $+", "y", "@@ c.swift 0+", "y", "@@ d.swift 3-5 [a ... b]", "@@ e.swift 7~", "@@ f.swift *~/", "@@ g.swift 4+",
      "@@ read h.swift 1-20", "@@ find Sources +2", "@@ % *~", "@@ again"
    ].joined(separator: "\n")
    let files = WrittenFile.all(name: "mcp__txt__tool", input: ["spec": .string(spec)])

    #expect(files.filter(\.isWhole).map(\.path) == ["My Applet/Main.swift"])
    #expect(files.filter { !$0.isWhole }.map(\.path) == ["a.swift", "b.swift", "c.swift", "d.swift", "e.swift", "f.swift", "g.swift"])
  }
}
