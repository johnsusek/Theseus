import ClaudeWorkspace
import Foundation
import Testing
@testable import TheseusCore
import TheseusStorage

/// Reads paths only, so nothing is made in the app's own folder.
struct DisplayPathTests {
  let project = FolderlessProjects(recordsDirectory: AppPaths.support).directory.appending(path: "Trip")

  @Test func pathsInAProjectMadeByNameStartAtItsName() {
    #expect(isFolderless(project))
    #expect(displayPath(project.path) == "Trip")
    #expect(displayPath(project.appending(path: "photos/a.png").path, abbreviated: false) == "Trip/photos/a.png")
    #expect(displayAddress(project.appending(path: "page.html").absoluteString) == "Trip/page.html")
    #expect(displayAddress(project.appending(path: "page.html").path) == "Trip/page.html")
    #expect(projectTip(project) == nil)
    #expect(!canReveal(project.appending(path: "page.html")))
    #expect(copySource(path: project.appending(path: "page.html").path) == nil)
  }

  @Test func theFolderOfItsMemoriesStartsAtItsNameToo() {
    let memory = "/Users/me/.claude/projects/\(ClaudePaths.projectFolderName(of: project))/memory/plan.md"

    #expect(displayPath(memory) == "Trip/memory/plan.md")
    #expect(!canReveal(URL(filePath: memory)))
    #expect(copySource(path: memory) == nil)
  }

  @Test func otherPathsReadInFull() {
    let home = FileManager.default.homeDirectoryForCurrentUser

    #expect(!isFolderless(home.appending(path: "Code/app")))
    #expect(displayPath(home.appending(path: "Code/app").path) == "~/Code/app")
    #expect(displayPath("/tmp/app", abbreviated: false) == "/tmp/app")
    #expect(displayAddress("https://example.com/a") == "https://example.com/a")
    #expect(projectTip(URL(filePath: "/tmp/app")) == "/tmp/app")
    #expect(canReveal(AppPaths.support))
    #expect(copySource(path: "/tmp/app")?.text == "/tmp/app")
  }
}
