import ClaudeEngine
import Foundation
import Testing
import TheseusCore

struct BrowserFileAccessTests {
  @Test func asksOnlyForFilesOutsideTheProject() throws {
    let project = FileManager.default.temporaryDirectory.appending(path: "browser-access-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: project) } }
    try Data().write(to: project.appending(path: "index.html"))

    let home = NSHomeDirectory()
    let inside = project.appending(path: "index.html").path

    #expect(BrowserFileAccess.outsideFiles("navigate", ["url": "https://example.com"], project: project).isEmpty)
    #expect(BrowserFileAccess.outsideFiles("navigate", ["url": "index.html"], project: project).isEmpty)
    #expect(BrowserFileAccess.outsideFiles("preview_start", ["url": .string(inside)], project: project).isEmpty)
    #expect(BrowserFileAccess.outsideFiles("navigate", ["url": "~/.aws/credentials"], project: project) == [home + "/.aws/credentials"])
    #expect(BrowserFileAccess.outsideFiles("navigate", ["url": "file:///etc/hosts"], project: project).count == 1)
    #expect(BrowserFileAccess.outsideFiles("tabs_create", ["url": .string(project.path + "/../secret.txt")], project: project).count == 1)
    #expect(BrowserFileAccess.outsideFiles("file_upload", ["paths": [.string(inside), .string(home + "/.ssh/id_rsa")]], project: project) == [home + "/.ssh/id_rsa"])
    #expect(BrowserFileAccess.outsideFiles("browser_batch", ["actions": [["name": "navigate", "input": ["url": "/etc/hosts"]]]], project: project).count == 1)
    #expect(BrowserFileAccess.outsideFiles("read_page", ["url": "/etc/hosts"], project: project).isEmpty)
  }

  @Test func treatsAddedFoldersAsTheProjects() throws {
    let project = URL(filePath: "/Users/me/Code/App")
    let notes = URL(filePath: "/Users/me/Notes/App")

    #expect(BrowserFileAccess.outsideFiles("navigate", ["url": "/Users/me/Notes/App/report.html"], project: project, folders: [notes]).isEmpty)
    #expect(BrowserFileAccess.outsideFiles("file_upload", ["paths": ["/Users/me/Notes/App/a.png", "/Users/me/Notes/Other/b.png"]], project: project, folders: [notes]) == ["/Users/me/Notes/Other/b.png"])
    #expect(BrowserFileAccess.outsideFiles("navigate", ["url": "/Users/me/Notes/App/report.html"], project: project).count == 1)
  }
}
