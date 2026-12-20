import Foundation
import Testing
@testable import TheseusCore
import UniformTypeIdentifiers

@MainActor
struct ViewerFileDraftTests {
  @Test func savesExactUTF8WithTheOriginalBOMLineEndingsAndMode() async throws {
    try await withAsyncFolder { folder in
      let file = folder.appending(path: "script.sh")
      let bom = Data([0xEF, 0xBB, 0xBF])
      let original = "#!/bin/sh\r\nprintf 'café'\n"
      try (bom + Data(original.utf8)).write(to: file)
      try FileManager.default.setAttributes([.posixPermissions: 0o754], ofItemAtPath: file.path)

      let draft = try ViewerFileDraft(contentsOf: file)
      #expect(!draft.isDirty)
      #expect(draft.text == original)

      let edited = original.replacingOccurrences(of: "café", with: "🧪")
      draft.text = edited
      try draft.save()

      #expect(!draft.isDirty)
      #expect(try Data(contentsOf: file) == bom + Data(edited.utf8))
      let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
      #expect(permissions == 0o754)
      #expect(try await !draft.refreshFromDisk())
    }
  }

  @Test func followsEachEditAndSaveInItsDirtyState() throws {
    try withFolder { folder in
      let file = folder.appending(path: "notes.md")
      try Data("caf\u{E9}".utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)

      draft.text = "cafe\u{301}"
      #expect(draft.isDirty)
      draft.text = "caf\u{E9}"
      #expect(!draft.isDirty)
      draft.text = "tea"
      #expect(draft.isDirty)
      try draft.save()
      #expect(!draft.isDirty)
      draft.revert()
      #expect(!draft.isDirty)
    }
  }

  @Test func recognizesExtensionlessTextAndRejectsBinaryOrMalformedFiles() throws {
    try withFolder { folder in
      let text = folder.appending(path: "Makefile")
      let contents = String(repeating: "a", count: 4095) + "🧪"
      try Data(contents.utf8).write(to: text)

      #expect(try ViewerFileDraft(contentsOf: text).text == contents)
      #expect(throws: ViewerFileDraft.Failure.unsupported) { try ViewerFileDraft(contentsOf: folder) }

      for (name, bytes) in [("binary", Data([65, 0, 66])), ("broken.txt", Data([0xC3, 0x28]))] {
        let file = folder.appending(path: name)
        try bytes.write(to: file)

        #expect(throws: ViewerFileDraft.Failure.unsupported) { try ViewerFileDraft(contentsOf: file) }
      }
    }
  }

  @Test func rejectsTextLargerThanTheEditorTakes() throws {
    try withFolder { folder in
      let file = folder.appending(path: "build.log")
      try Data(repeating: 0x61, count: Int(ViewerFileDraft.sizeLimit)).write(to: file)

      #expect(try ViewerFileDraft(contentsOf: file).text.utf8.count == Int(ViewerFileDraft.sizeLimit))

      try Data(repeating: 0x61, count: Int(ViewerFileDraft.sizeLimit) + 1).write(to: file)

      #expect(throws: ViewerFileDraft.Failure.unsupported) { try ViewerFileDraft(contentsOf: file) }
    }
  }

  @Test func savesAgainAfterGrowingPastTheLimit() async throws {
    try await withAsyncFolder { folder in
      let file = folder.appending(path: "notes.txt")
      try Data("small".utf8).write(to: file)

      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = String(repeating: "a", count: Int(ViewerFileDraft.sizeLimit) + 1)
      try draft.save()
      #expect(try await !draft.refreshFromDisk())

      draft.text = "smaller"
      try draft.save()
      #expect(try Data(contentsOf: file) == Data("smaller".utf8))
    }
  }

  @Test(.enabled(if: UTType(filenameExtension: "svg") == .svg))
  func rejectsKnownMediaEvenWhenItIsUTF8() throws {
    try withFolder { folder in
      let file = folder.appending(path: "image.svg")
      try Data("<svg/>".utf8).write(to: file)

      #expect(throws: ViewerFileDraft.Failure.unsupported) { try ViewerFileDraft(contentsOf: file) }
    }
  }

  @Test func refreshesAnUntouchedDraftThenSavesAgainstTheNewVersion() async throws {
    try await withAsyncFolder { folder in
      let file = folder.appending(path: "README.md")
      try Data("# Original\r\n".utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)
      try Data("# From disk\r\n".utf8).write(to: file, options: .atomic)

      #expect(try await draft.refreshFromDisk())
      #expect(draft.text == "# From disk\r\n")
      #expect(!draft.isDirty)

      draft.text = "# Edited\r\n"
      try draft.save()
      #expect(try Data(contentsOf: file) == Data("# Edited\r\n".utf8))
    }
  }

  @Test func sharesOneDraftPerFileSoEditsFromEitherHolderSave() throws {
    try withFolder { folder in
      let file = folder.appending(path: "NOTES.md")
      try Data("# Tasks\n\n- one\n".utf8).write(to: file)
      let first = try ViewerFileDraft.shared(at: file)
      let second = try ViewerFileDraft.shared(at: folder.appending(path: "./NOTES.md"))
      #expect(first === second)

      first.text = "# Tasks\n\n- one, edited\n"
      try first.save()
      second.text += "- two\n"
      try second.save()
      #expect(try Data(contentsOf: file) == Data("# Tasks\n\n- one, edited\n- two\n".utf8))

      second.text += "- three\n"
      first.revert()
      #expect(!second.isDirty)
      #expect(second.text == "# Tasks\n\n- one, edited\n- two\n")
    }
  }

  @Test func keepsADraftInConflictWhenAnotherFileTakesItsPath() async throws {
    try await withAsyncFolder { folder in
      let file = folder.appending(path: "notes.md")
      let replacement = folder.appending(path: "replacement.md")
      try Data("same\n".utf8).write(to: file)
      try Data("same\n".utf8).write(to: replacement)
      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = "edited\n"
      try FileManager.default.moveItem(at: file, to: folder.appending(path: "moved.md"))
      try FileManager.default.moveItem(at: replacement, to: file)

      await #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try await draft.refreshFromDisk() }
    }
  }

  @Test func savesIntoAHardLinkedFile() throws {
    try withFolder { folder in
      let file = folder.appending(path: "notes.md")
      let link = folder.appending(path: "link.md")
      try Data("before\n".utf8).write(to: file)
      try FileManager.default.linkItem(at: file, to: link)
      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = "after\n"
      try draft.save()

      #expect(try Data(contentsOf: link) == Data("after\n".utf8))
    }
  }

  @Test(arguments: [false, true])
  func restoresBothHardLinksAfterAWriteFailure(_ partial: Bool) throws {
    struct Interrupted: Error {}

    try withFolder { folder in
      let file = folder.appending(path: "notes.md")
      let link = folder.appending(path: "link.md")
      let original = Data("before\n".utf8)
      try original.write(to: file)
      try FileManager.default.linkItem(at: file, to: link)
      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = "different contents\n"

      #expect(throws: Interrupted.self) {
        try draft.save { handle, bytes in
          if partial { try handle.write(contentsOf: bytes.prefix(2)) }

          throw Interrupted()
        }
      }
      #expect(try Data(contentsOf: file) == original)
      #expect(try Data(contentsOf: link) == original)
      #expect(draft.isDirty)
      try draft.save()
      #expect(try Data(contentsOf: link) == Data(draft.text.utf8))
    }
  }

  @Test func discardCheckRejectsNewerEditsAndDifferentDrafts() throws {
    try withFolder { folder in
      let file = folder.appending(path: "notes.md")
      try Data("before\n".utf8).write(to: file)
      let first = try ViewerFileDraft.shared(at: file)
      first.text = "first"
      let check = first.discardCheck
      let second = try ViewerFileDraft.shared(at: file)
      #expect(check.matches(second))

      let replacement = try ViewerFileDraft(contentsOf: file)
      replacement.text = "replacement"
      #expect(!check.matches(replacement))
      second.text = "newer"
      #expect(!check.matches(first))
      #expect(first.text == "newer")
    }
  }

  @Test func mergesAnExternalWriteToOtherLinesIntoADraft() async throws {
    try await withAsyncFolder { folder in
      let file = folder.appending(path: "notes.md")
      try Data("# Title\n\nfirst\n\nsecond\n".utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = "# Title\n\nfirst, edited here\n\nsecond\n"
      try Data("# Title\n\nfirst\n\nsecond\nthird from agent\n".utf8).write(to: file, options: .atomic)

      #expect(try await draft.refreshFromDisk())
      #expect(draft.text == "# Title\n\nfirst, edited here\n\nsecond\nthird from agent\n")
      #expect(draft.isDirty)

      try draft.save()
      #expect(try Data(contentsOf: file) == Data("# Title\n\nfirst, edited here\n\nsecond\nthird from agent\n".utf8))
    }
  }

  @Test func secondEditSurvivesAnEightThousandLineExternalRewrite() async throws {
    try await withAsyncFolder { folder in
      let file = folder.appending(path: "notes.txt")
      let base = (1...8_000).map { "old line \($0)\n" }.joined()
      let theirs = base.replacingOccurrences(of: "old line", with: "new line")
      try Data(base.utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = "first local edit\n" + base
      try Data(theirs.utf8).write(to: file)
      var comparisons = 0

      await #expect(throws: ViewerFileDraft.Failure.changedOnDisk) {
        try await draft.refreshFromDisk { base, ours, theirs in
          comparisons += 1
          if comparisons == 1 { draft.text += "second local edit\n" }

          return await Task.detached { mergeText(base: base, ours: ours, theirs: theirs) }.value
        }
      }

      #expect(comparisons == 2)
      #expect(draft.text.hasSuffix("second local edit\n"))
      #expect(try String(contentsOf: file, encoding: .utf8) == theirs)
    }
  }

  @Test func mergesOnlyWhenTheSidesTouchDifferentLines() {
    let base = "one\ntwo\nthree\nfour\n"

    #expect(mergeText(base: base, ours: "ONE\ntwo\nthree\nfour\n", theirs: "one\ntwo\nthree\nFOUR\n") == "ONE\ntwo\nthree\nFOUR\n")
    #expect(mergeText(base: base, ours: "one\ntwo\nthree\n", theirs: "zero\none\ntwo\nthree\nfour\n") == "zero\none\ntwo\nthree\n")
    #expect(mergeText(base: base, ours: "one\nTWO\nthree\nfour\n", theirs: "one\nTWO\nthree\nfour\nfive\n") == "one\nTWO\nthree\nfour\nfive\n")
    #expect(mergeText(base: base, ours: "one\nTWO\nthree\nfour\n", theirs: "one\n2\nthree\nfour\n") == nil)
    #expect(mergeText(base: base, ours: "one\nTWO\nthree\nfour\n", theirs: "one\ntwo\nTHREE\nfour\n") == nil)
    #expect(mergeText(base: base, ours: "one\nmine\ntwo\nthree\nfour\n", theirs: "one\ntheirs\ntwo\nthree\nfour\n") == nil)
  }

  @Test func mergesCRLFLinesAndKeepsAnEquivalentUnicodeEdit() throws {
    let crlf = try #require(mergeText(base: "one\r\ntwo\r\nthree\r\nfour\r\n", ours: "ONE\r\ntwo\r\nthree\r\nfour\r\n", theirs: "one\r\ntwo\r\nthree\r\nFOUR\r\n"))
    #expect(crlf.utf8.elementsEqual("ONE\r\ntwo\r\nthree\r\nFOUR\r\n".utf8))

    let decomposed = "cafe\u{301}\ntwo\nthree\n"
    let unicode = try #require(mergeText(base: "caf\u{E9}\ntwo\nthree\n", ours: decomposed, theirs: "caf\u{E9}\ntwo\nTHREE\n"))
    #expect(unicode.utf8.elementsEqual("cafe\u{301}\ntwo\nTHREE\n".utf8))
  }

  @Test func keepsBothVersionsWhenAnExternalWriteConflictsWithADraft() async throws {
    try await withAsyncFolder { folder in
      let file = folder.appending(path: "notes.txt")
      try Data("original".utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = "local"
      try Data("external".utf8).write(to: file)

      await #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try await draft.refreshFromDisk() }
      #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try draft.save() }
      #expect(draft.isDirty)
      #expect(draft.text == "local")
      #expect(try Data(contentsOf: file) == Data("external".utf8))
    }
  }

  @Test func doesNotWriteThroughAnExternalReplacementOrDeletion() throws {
    try withFolder { folder in
      let file = folder.appending(path: "notes.txt")
      try Data("same bytes".utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = "local"
      try FileManager.default.moveItem(at: file, to: folder.appending(path: "old.txt"))
      try Data("same bytes".utf8).write(to: file)

      #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try draft.save() }
      #expect(try Data(contentsOf: file) == Data("same bytes".utf8))

      try FileManager.default.removeItem(at: file)
      #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try draft.save() }
      #expect(!FileManager.default.fileExists(atPath: file.path))
      #expect(draft.text == "local")
    }
  }

  @Test func savesThroughASymlinkButRejectsARetargetedSymlink() throws {
    try withFolder { folder in
      let first = folder.appending(path: "first.txt")
      let second = folder.appending(path: "second.txt")
      let link = folder.appending(path: "linked.txt")
      try Data("one".utf8).write(to: first)
      try Data("two".utf8).write(to: second)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
      let draft = try ViewerFileDraft(contentsOf: link)

      draft.text = "one edited"
      try draft.save()
      #expect(try Data(contentsOf: first) == Data("one edited".utf8))
      #expect(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)

      draft.text = "local"
      try FileManager.default.removeItem(at: link)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
      #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try draft.save() }
      #expect(try Data(contentsOf: first) == Data("one edited".utf8))
      #expect(try Data(contentsOf: second) == Data("two".utf8))
    }
  }

  @Test func refreshKeepsADirtyDraftOnItsFileWhenTheSymlinkMoves() async throws {
    try await withAsyncFolder { folder in
      let first = folder.appending(path: "first.txt")
      let second = folder.appending(path: "second.txt")
      let link = folder.appending(path: "linked.txt")
      try Data("same".utf8).write(to: first)
      try Data("same".utf8).write(to: second)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: first)
      let draft = try ViewerFileDraft(contentsOf: link)

      draft.text = "edited"
      try FileManager.default.removeItem(at: link)
      try FileManager.default.createSymbolicLink(at: link, withDestinationURL: second)
      await #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try await draft.refreshFromDisk() }
      #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try draft.save() }
      #expect(try Data(contentsOf: first) == Data("same".utf8))
      #expect(try Data(contentsOf: second) == Data("same".utf8))
      #expect(draft.text == "edited")
    }
  }

  @Test func savesChangesToTheUnicodeRepresentation() throws {
    try withFolder { folder in
      let file = folder.appending(path: "notes.txt")
      try Data("café".utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)
      let decomposed = "cafe\u{0301}"
      #expect(decomposed == draft.text)

      draft.text = decomposed
      #expect(draft.isDirty)
      try draft.save()
      #expect(try Data(contentsOf: file) == Data(decomposed.utf8))
    }
  }

  private func withAsyncFolder(_ use: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerFileDraftTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try await use(folder)
  }

  private func withFolder(_ use: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerFileDraftTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try use(folder)
  }
}
