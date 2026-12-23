@testable import AppletHost
import Foundation
import Testing
import TheseusCore
import Triggers

@Suite struct DockTriggersTests {
  /// A trigger file in a folder of its own, removed when the test ends.
  private func trigger(_ text: String) throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appending(path: "dock-triggers-\(UUID().uuidString)/.claude/triggers", directoryHint: .isDirectory)
    let file = folder.appending(path: "catalog.md")

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(text.utf8).write(to: file)
    return file
  }

  private let manual = """
    ---
    name: Catalog photos
    on: manual
    ---
    Catalog them.
    """

  @Test func anUnapprovedTriggerSaysSoAndCanBeChosen() throws {
    let file = try trigger(manual)
    let item = DockHost.menuItem(for: file, in: TriggerRegistry())

    #expect(item == ShellMenuItem(id: file.path, title: "Catalog photos", subtitle: TriggerState.unapproved.label))
    #expect(item.isEnabled)
  }

  @Test func anApprovedTriggerIsCheckedUntilItIsPaused() throws {
    let file = try trigger(manual)
    let hash = try TriggerFile.read(file).hash
    var registry = TriggerRegistry(triggers: [file.path: .init(hash: hash, approvedAt: .now)])

    #expect(DockHost.menuItem(for: file, in: registry) == ShellMenuItem(id: file.path, title: "Catalog photos", isOn: true))

    registry.triggers[file.path]?.paused = true
    #expect(DockHost.menuItem(for: file, in: registry) == ShellMenuItem(id: file.path, title: "Catalog photos", subtitle: TriggerState.paused.label))

    registry.triggers[file.path]?.paused = false
    registry.pausedAll = true
    #expect(DockHost.menuItem(for: file, in: registry) == ShellMenuItem(id: file.path, title: "Catalog photos", subtitle: TriggerState.pausedAll.label))
  }

  @Test func anEditedTriggerWaitsForApprovalAgain() throws {
    let file = try trigger(manual)
    let registry = TriggerRegistry(triggers: [file.path: .init(hash: "an earlier hash", approvedAt: .now)])

    #expect(DockHost.menuItem(for: file, in: registry).subtitle == TriggerState.edited.label)
  }

  @Test func aFileThatDoesNotParseIsListedByItsFileNameAndCannotBeChosen() throws {
    let file = try trigger("no frontmatter")
    let item = DockHost.menuItem(for: file, in: TriggerRegistry())

    #expect(item.title == "catalog")
    #expect(!item.isEnabled)
    #expect(item.subtitle == TriggerFile.Problem.noFrontmatter.localizedDescription)
  }

  @Test func onlyOnePathComponentNamesALibraryEntry() {
    #expect(DockHost.isLibraryId("home-inventory"))
    #expect(DockHost.isLibraryId("home-inventory-2"))

    for id in ["", ".", "..", "a/b", "../x", "/etc", String(repeating: "a", count: 65)] { #expect(!DockHost.isLibraryId(id)) }
  }
}
