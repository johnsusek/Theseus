import Foundation
import Testing
import TheseusCore
import UniformTypeIdentifiers

@MainActor
struct ViewerFileDraftTests {
  @Test func savesExactUTF8WithTheOriginalBOMLineEndingsAndMode() throws {
    try withFolder { folder in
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
      #expect(try !draft.refreshFromDisk())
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

  @Test(.enabled(if: UTType(filenameExtension: "svg") == .svg))
  func rejectsKnownMediaEvenWhenItIsUTF8() throws {
    try withFolder { folder in
      let file = folder.appending(path: "image.svg")
      try Data("<svg/>".utf8).write(to: file)

      #expect(throws: ViewerFileDraft.Failure.unsupported) { try ViewerFileDraft(contentsOf: file) }
    }
  }

  @Test func refreshesAnUntouchedDraftThenSavesAgainstTheNewVersion() throws {
    try withFolder { folder in
      let file = folder.appending(path: "README.md")
      try Data("# Original\r\n".utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)
      try Data("# From disk\r\n".utf8).write(to: file, options: .atomic)

      #expect(try draft.refreshFromDisk())
      #expect(draft.text == "# From disk\r\n")
      #expect(!draft.isDirty)

      draft.text = "# Edited\r\n"
      try draft.save()
      #expect(try Data(contentsOf: file) == Data("# Edited\r\n".utf8))
    }
  }

  @Test func keepsBothVersionsWhenAnExternalWriteConflictsWithADraft() throws {
    try withFolder { folder in
      let file = folder.appending(path: "notes.txt")
      try Data("original".utf8).write(to: file)
      let draft = try ViewerFileDraft(contentsOf: file)
      draft.text = "local"
      try Data("external".utf8).write(to: file)

      #expect(throws: ViewerFileDraft.Failure.changedOnDisk) { try draft.refreshFromDisk() }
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

  private func withFolder(_ use: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "ViewerFileDraftTests-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }

    try use(folder)
  }
}
