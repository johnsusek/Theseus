import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppletVersionsTests {
  private func entry() throws -> (root: URL, applet: URL, versions: AppletVersions) {
    let root = FileManager.default.temporaryDirectory.appending(path: "app-versions-\(UUID().uuidString)", directoryHint: .isDirectory)
    let applet = root.appending(path: "applet", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: applet.appending(path: "items"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: applet.appending(path: "attachments"), withIntermediateDirectories: true)

    return (root, applet, AppletVersions(folder: applet))
  }

  private func write(_ text: String, _ path: String, in applet: URL) throws {
    try Data(text.utf8).write(to: applet.appending(path: path))
  }

  private func read(_ path: String, in applet: URL) throws -> String { try String(contentsOf: applet.appending(path: path), encoding: .utf8) }

  private func remove(_ root: URL) {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }

  @Test func twoCommitsGiveTwoVersions() async throws {
    let (root, applet, versions) = try entry()
    defer { remove(root) }

    try write("one", "Main.swift", in: applet)
    let first = try await versions.commit("First")
    try write("two", "Main.swift", in: applet)
    let second = try await versions.commit("Second", prompt: "6F1E")
    let listed = try await versions.list()

    #expect(listed.map(\.message) == ["Second", "First"])
    #expect(listed.map(\.id) == [second?.id, first?.id].compactMap(\.self))
    #expect(listed[0].prompt == "6F1E")
    #expect(listed[1].prompt == nil)
    #expect(try await versions.list(limit: 1).count == 1)
    #expect(try await versions.version(before: ["6F1E"]) == listed[1])
    #expect(try await versions.version(before: ["nope"]) == nil)
  }

  @Test func nothingIsCommittedWhenNothingChanged() async throws {
    let (root, applet, versions) = try entry()
    defer { remove(root) }

    #expect(try await versions.commit("Empty") == nil)

    try write("one", "Main.swift", in: applet)

    #expect(try await versions.commit("First") != nil)
    #expect(try await versions.commit("Again") == nil)
    #expect(try await versions.list().count == 1)
  }

  @Test func restoreBringsBackCodeAndDataAndKeepsThePreRestoreState() async throws {
    let (root, applet, versions) = try entry()
    defer { remove(root) }

    try write("one", "Main.swift", in: applet)
    try write("{\"id\":\"a\"}", "items/a.json", in: applet)
    let first = try #require(try await versions.commit("First"))

    try write("two", "Main.swift", in: applet)
    try write("{\"id\":\"b\"}", "items/b.json", in: applet)
    try FileManager.default.removeItem(at: applet.appending(path: "items/a.json"))

    try await versions.restore(first.id)

    #expect(try read("Main.swift", in: applet) == "one")
    #expect(try read("items/a.json", in: applet) == "{\"id\":\"a\"}")
    #expect(!FileManager.default.fileExists(atPath: applet.appending(path: "items/b.json").path))

    let newest = try #require(try await versions.list().first)

    #expect(newest.message == "Before restore")
    #expect(try await versions.list().count == 2)

    try await versions.restore(newest.id)

    #expect(try read("Main.swift", in: applet) == "two")
    #expect(try read("items/b.json", in: applet) == "{\"id\":\"b\"}")
    #expect(!FileManager.default.fileExists(atPath: applet.appending(path: "items/a.json").path))
  }

  @Test func attachmentsSurviveARestore() async throws {
    let (root, applet, versions) = try entry()
    defer { remove(root) }

    try write("one", "Main.swift", in: applet)
    let first = try #require(try await versions.commit("First"))
    try write("photo", "attachments/IMG.heic", in: applet)
    try FileManager.default.createDirectory(at: applet.appending(path: ".previews"), withIntermediateDirectories: true)
    try write("preview", ".previews/IMG.heic.jpg", in: applet)
    try write("two", "Main.swift", in: applet)

    try await versions.restore(first.id)

    #expect(try read("attachments/IMG.heic", in: applet) == "photo")
    #expect(try read(".previews/IMG.heic.jpg", in: applet) == "preview")
    #expect(try read("Main.swift", in: applet) == "one")
    #expect(try await versions.list().count == 2)
  }

  @Test func aHookInTheFolderNeverRuns() async throws {
    let (root, applet, versions) = try entry()
    defer { remove(root) }

    let marker = root.appending(path: "ran")
    let hook = "#!/bin/sh\ntouch \(marker.path)\n"

    for path in ["hooks/pre-commit", ".git/hooks/pre-commit", ".git/hooks/post-commit"] {
      try FileManager.default.createDirectory(at: applet.appending(path: path).deletingLastPathComponent(), withIntermediateDirectories: true)
      try write(hook, path, in: applet)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: applet.appending(path: path).path)
    }

    try write("one", "Main.swift", in: applet)
    try await versions.initialize()

    // A hook in the git directory itself would run without the flag that turns hooks off.
    // (post-commit, which --no-verify does not skip.)
    let own = versions.gitDirectory.appending(path: "hooks/post-commit")
    try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(hook.utf8).write(to: own)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: own.path)

    #expect(try await versions.commit("First") != nil)
    #expect(try await versions.commit("Second") == nil)
    #expect(!FileManager.default.fileExists(atPath: marker.path))
  }

  @Test func anEditedPromptWhoseTurnChangedNothingGoesBackToBeforeTheNextTurnThatDid() async throws {
    let (root, applet, versions) = try entry()
    defer { remove(root) }

    try write("one", "Main.swift", in: applet)
    let first = try await versions.commit("First", prompt: "p1")
    // p2's turn changed nothing, so it saved no version.
    #expect(try await versions.commit("Second", prompt: "p2") == nil)
    try write("three", "Main.swift", in: applet)
    try await versions.commit("Third", prompt: "p3")

    #expect(try await versions.version(before: ["p2", "p3"]) == first)
    #expect(try await versions.version(before: ["p2"]) == nil)
  }

  @Test func aTurnsMessageIsItsPromptsFirstLineWithText() {
    #expect(AppletVersions.message(forPrompt: "\n  \n  Add a room column  \nand sort by it") == "Add a room column")
    #expect(AppletVersions.message(forPrompt: String(repeating: "x", count: 150)).count == 100)
    #expect(AppletVersions.message(forPrompt: " \n ").isEmpty)
  }

  @Test func theMenuListsTheThirtyNewestWithTheirDates() {
    let versions = (0..<40).map { index in
      AppletVersions.Version(id: "v\(index)", date: Date(timeIntervalSince1970: Double(index)), message: index == 1 ? "" : "Change \(index)", prompt: nil)
    }
    let entries = AppletVersions.menuEntries(versions) { "t\(Int($0.timeIntervalSince1970))" }

    #expect(entries.count == 30)
    #expect(entries[0] == AppletVersions.MenuEntry(id: "v0", title: "Change 0", subtitle: "t0"))
    #expect(entries[1] == AppletVersions.MenuEntry(id: "v1", title: "t1", subtitle: nil))
    #expect(entries.last?.id == "v29")
  }
}
