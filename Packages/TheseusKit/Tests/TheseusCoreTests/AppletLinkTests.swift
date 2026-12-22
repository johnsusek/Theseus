import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppletLinkTests {
  @Test func readsOwnerRepoPathAndRef() throws {
    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets/kitchen/pantry?ref=v1.2")!))

    #expect(link.owner == "someone")
    #expect(link.repo == "applets")
    #expect(link.path == "kitchen/pantry")
    #expect(link.ref == "v1.2")
    #expect(link.address == "theseus://github.com/someone/applets/kitchen/pantry")
    #expect(link.id.count == 16)
    #expect(link.folder.lastPathComponent == "applet")
  }

  @Test func theRepoRootNeedsNoPathAndRefIsOptional() throws {
    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/pantry")!))

    #expect(link.path.isEmpty)
    #expect(link.ref == nil)
  }

  @Test func idIgnoresRefAndOwnerCase() throws {
    let first = try #require(AppletLink(URL(string: "theseus://github.com/Someone/Applets/pantry?ref=main")!))
    let second = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets/pantry")!))
    let other = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets/timers")!))

    #expect(first.id == second.id)
    #expect(first.id != other.id)
  }

  @Test func comparesRepositoryAndFolderBeforeReusingAnInstall() throws {
    let link = try #require(AppletLink(URL(string: "theseus://github.com/Someone/Applets/Pantry?ref=main")!))

    #expect(link.matchesAddress("theseus://github.com/someone/applets/Pantry"))
    #expect(!link.matchesAddress("theseus://github.com/someone/applets/pantry"))
    #expect(!link.matchesAddress("theseus://github.com/another/applets/Pantry"))
    #expect(!link.matchesAddress("theseus://github.com/someone/applets/Pantry?ref=main"))
  }

  @Test(arguments: [
    "https://github.com/someone/applets",
    "theseus://gitlab.com/someone/applets",
    "theseus://github.com/someone",
    "theseus://github.com/someone/applets/../secrets",
    "theseus://github.com/someone/applets/a%2Fb",
    "theseus://github.com/someone/applets//pantry",
    "theseus://github.com/someone/applets?ref=--upload-pack",
    "theseus://github.com/someone/applets?ref=a..b",
    "theseus://github.com/someone/applets?ref=",
    "theseus://github.com/someone/applets?ref=refs/pull/1/head",
    "theseus://github.com/someone/applets?ref=0123456789abcdef0123456789abcdef01234567",
    "theseus://github.com/someone/applets?ref=release/./stable",
  ])
  func refusesOtherAddresses(_ address: String) {
    #expect(AppletLink(URL(string: address)!) == nil)
  }

  @Test func aProjectSourceRecordIsIgnored() throws {
    let entry = FileManager.default.temporaryDirectory.appending(path: "AppletLinkTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let applet = entry.appending(path: "applet", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: applet, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: entry) } }

    #expect(try AppletSource.read(appletFolder: applet) == nil)

    let source = AppletSource(address: "theseus://github.com/someone/applets", ref: nil, commit: "0123456789abcdef")
    try source.write(in: entry)

    #expect(try AppletSource.read(appletFolder: applet) == nil)
    #expect(try JSONDecoder().decode(AppletSource.self, from: Data(contentsOf: AppletSource.file(in: entry))) == source)
    #expect(source.shortCommit == "0123456")
  }

  @Test func aLibrarySourceRecordIsRead() throws {
    let library = FileManager.default.temporaryDirectory.appending(path: "AppletLinkTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let entry = library.appending(path: "0123456789abcdef", directoryHint: .isDirectory)
    let applet = entry.appending(path: "applet", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: applet, withIntermediateDirectories: true)
    defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: library) } }

    #expect(try AppletSource.read(appletFolder: applet, library: library) == nil)

    let source = AppletSource(address: "theseus://github.com/someone/applets", ref: nil, commit: "0123456789abcdef")
    try source.write(in: entry)

    #expect(try AppletSource.read(appletFolder: applet, library: library) == source)
    #expect(try AppletSource.read(appletFolder: entry, library: library) == nil)
  }
}

@Suite struct AppletDownloadTests {
  private let manager = FileManager.default
  private let commit = String(repeating: "ab", count: 20)

  /// A tarball holding one top folder with `applets/pantry` in it.
  private func fixture(symlink: Bool = false, largeFile: String? = nil) throws -> URL {
    let base = manager.temporaryDirectory.appending(path: "AppletDownloadTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let repo = base.appending(path: "repos/someone/applets", directoryHint: .isDirectory)
    let source = base.appending(path: "source", directoryHint: .isDirectory)
    let applet = source.appending(path: "someone-applets-abababa/applets/pantry", directoryHint: .isDirectory)

    for folder in [repo.appending(path: "tarball"), applet] { try manager.createDirectory(at: folder, withIntermediateDirectories: true) }

    try Data(#"{"name": "Pantry"}"#.utf8).write(to: applet.appending(path: "applet.json"))
    try Data("struct Main {}".utf8).write(to: applet.appending(path: "Main.swift"))

    let other = source.appending(path: "someone-applets-abababa/unrelated.json")
    try Data(count: AppletImport.byteLimit + 1).write(to: other)

    if let largeFile { try Data(count: AppletImport.byteLimit + 1).write(to: applet.appending(path: largeFile)) }
    if symlink { try manager.createSymbolicLink(atPath: applet.appending(path: "hosts.swift").path, withDestinationPath: "/etc/hosts") }

    let tar = Process()
    tar.executableURL = URL(filePath: "/usr/bin/tar")
    tar.arguments = ["-czf", repo.appending(path: "tarball/\(commit)").path, "-C", source.path, "someone-applets-abababa"]
    try tar.run()
    tar.waitUntilExit()
    #expect(tar.terminationStatus == 0)

    return base
  }

  @Test func stagesThePinnedCommit() async throws {
    let base = try fixture()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: base) } }

    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets/applets/pantry")!))
    let staged = try await stage(link, from: base)
    defer { #expect(throws: Never.self) { try manager.removeItem(at: staged.staging) } }

    #expect(staged.commit == commit)
    #expect(!manager.fileExists(atPath: staged.root.appending(path: "unrelated.json").path))
    #expect(try AppletImport.files(in: staged.root, path: link.path) == ["Main.swift", "applet.json"])
  }

  @Test func aRepoWithASymlinkIsRefused() async throws {
    let base = try fixture(symlink: true)
    defer { #expect(throws: Never.self) { try manager.removeItem(at: base) } }

    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets/applets/pantry")!))
    await #expect(throws: AppletImport.Refusal.self) { try await stage(link, from: base) }
  }

  @Test func refusesAnOversizedAppletBeforeExtractingIt() async throws {
    let base = try fixture(largeFile: "large.json")
    defer { #expect(throws: Never.self) { try manager.removeItem(at: base) } }

    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets/applets/pantry")!))
    await #expect(throws: AppletImport.Refusal("The applet has more than 5 MiB of importable files.")) { try await stage(link, from: base) }
  }

  @Test func ignoredFilesDoNotCountAgainstTheAppletByteLimit() async throws {
    let base = try fixture(largeFile: "large.png")
    defer { #expect(throws: Never.self) { try manager.removeItem(at: base) } }

    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets/applets/pantry")!))
    let staged = try await stage(link, from: base)
    defer { #expect(throws: Never.self) { try manager.removeItem(at: staged.staging) } }

    #expect(try AppletImport.files(in: staged.root, path: link.path) == ["Main.swift", "applet.json"])
  }

  private func stage(_ link: AppletLink, from base: URL) async throws -> AppletDownload.Staged {
    try await AppletDownload(base: base).stage(link, commit: commit) { try Data(contentsOf: $0) }
  }

  private var metadata: Data { Data(#"{"full_name":"Someone/Applets","default_branch":"main"}"#.utf8) }

  private func reference(_ ref: String, type: String = "commit", sha: String) -> Data {
    Data("""
      {"ref":"\(ref)","object":{"type":"\(type)","sha":"\(sha)"}}
      """.utf8)
  }

  @Test func resolvesTheExactDefaultBranch() async throws {
    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets")!))
    let source = try await AppletDownload().source(of: link) { url in
      switch url.path() {
      case "/repos/someone/applets": metadata
      case "/repos/someone/applets/git/ref/heads/main": reference("refs/heads/main", sha: commit)
      default: nil
      }
    }

    #expect(source.commit == commit)
    #expect(source.resolvedRef == "refs/heads/main")
    #expect(source.isDefaultBranch == true)
  }

  @Test func resolvesAnAnnotatedTagAndKeepsItsIdentity() async throws {
    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets?ref=v1")!))
    let tag = String(repeating: "cd", count: 20)
    let source = try await AppletDownload().source(of: link) { url in
      switch url.path() {
      case "/repos/someone/applets": metadata
      case "/repos/someone/applets/git/ref/tags/v1": reference("refs/tags/v1", type: "tag", sha: tag)
      case "/repos/someone/applets/git/tags/\(tag)":
        Data("""
          {"sha":"\(tag)","object":{"type":"commit","sha":"\(commit)"}}
          """.utf8)
      default: nil
      }
    }

    #expect(source.commit == commit)
    #expect(source.ref == "v1")
    #expect(source.resolvedRef == "refs/tags/v1")
    #expect(source.isDefaultBranch == false)
    #expect(!source.matchesRef(of: AppletSource(address: link.address, ref: "v1", commit: commit, resolvedRef: "refs/heads/v1")))
  }

  @Test func refusesAMissingOrMismatchedRef() async throws {
    let link = try #require(AppletLink(URL(string: "theseus://github.com/someone/applets?ref=release")!))

    for data in [nil, reference("refs/heads/release-next", sha: commit)] {
      await #expect(throws: AppletImport.Refusal.self) {
        try await AppletDownload().source(of: link) { url in
          switch url.path() {
          case "/repos/someone/applets": metadata
          case "/repos/someone/applets/git/ref/heads/release": data
          default: nil
          }
        }
      }
    }
  }
}

@Suite struct AppletImportTests {
  private let manager = FileManager.default

  private func archive() throws -> URL {
    let root = manager.temporaryDirectory.appending(path: "AppletImportTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let applet = root.appending(path: "applets/pantry", directoryHint: .isDirectory)

    try manager.createDirectory(at: applet.appending(path: "Views"), withIntermediateDirectories: true)
    try Data(#"{"name": "Pantry"}"#.utf8).write(to: applet.appending(path: "applet.json"))
    try Data("struct Main {}".utf8).write(to: applet.appending(path: "Main.swift"))
    try Data("struct Row {}".utf8).write(to: applet.appending(path: "Views/Row.swift"))
    try Data("[]".utf8).write(to: applet.appending(path: "items.json"))
    try Data("# Pantry".utf8).write(to: applet.appending(path: "README.md"))
    try Data("binary".utf8).write(to: applet.appending(path: "icon.png"))
    try Data("echo".utf8).write(to: root.appending(path: "build.sh"))
    return root
  }

  @Test func copiesOnlySwiftJSONAndMarkdown() throws {
    let root = try archive()
    let destination = root.appending(path: "out", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    try AppletImport.copy(from: root, path: "applets/pantry", to: destination)

    let copied = manager.enumerator(atPath: destination.path)?.allObjects.compactMap { $0 as? String }.filter { !$0.hasSuffix("Views") }.sorted()
    #expect(copied == ["README.md", "Views/Row.swift", "applet.json", "items.json", "Main.swift"].sorted())
  }

  @Test func hiddenFilesAndFoldersAreLeftOut() throws {
    let root = try archive()
    let applet = root.appending(path: "applets/pantry")
    let destination = root.appending(path: "out", directoryHint: .isDirectory)
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    try manager.createDirectory(at: applet.appending(path: ".claude"), withIntermediateDirectories: true)
    try Data("{}".utf8).write(to: applet.appending(path: ".claude/settings.json"))
    try Data("{}".utf8).write(to: applet.appending(path: ".mcp.json"))
    try Data("struct Hidden {}".utf8).write(to: applet.appending(path: ".hidden.swift"))

    try AppletImport.copy(from: root, path: "applets/pantry", to: destination)

    let copied = manager.enumerator(atPath: destination.path)?.allObjects.compactMap { $0 as? String }.filter { !$0.hasSuffix("Views") }.sorted()
    #expect(copied == ["README.md", "Views/Row.swift", "applet.json", "items.json", "Main.swift"].sorted())
  }

  @Test func rejectsInvalidManifest() throws {
    let root = try archive()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    try Data("{}".utf8).write(to: root.appending(path: "applets/pantry/applet.json"))

    #expect(throws: DecodingError.self) {
      try AppletImport.copy(from: root, path: "applets/pantry", to: root.appending(path: "out"))
    }
  }

  @Test func rejectsAppletWithoutUsableSwiftFiles() throws {
    let root = try archive()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    let applet = root.appending(path: "applets/pantry")
    try manager.moveItem(at: applet.appending(path: "Main.swift"), to: applet.appending(path: ".Main.swift"))
    try manager.moveItem(at: applet.appending(path: "Views"), to: applet.appending(path: "vendor"))

    #expect(throws: AppletImport.Refusal.self) {
      try AppletImport.copy(from: root, path: "applets/pantry", to: root.appending(path: "out"))
    }
  }

  @Test func aSymlinkAnywhereRefusesTheApplet() throws {
    let root = try archive()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    try manager.createSymbolicLink(atPath: root.appending(path: "applets/pantry/Views/secrets.swift").path, withDestinationPath: "/etc/hosts")

    #expect(throws: AppletImport.Refusal("Views/secrets.swift is a symbolic link.")) { try AppletImport.files(in: root, path: "applets/pantry") }
  }

  @Test func refusesAnAppletOutsideTheArchiveThroughAnIntermediateSymlink() throws {
    let outside = try archive()
    let root = try archive()
    defer { for folder in [outside, root] { #expect(throws: Never.self) { try manager.removeItem(at: folder) } } }

    try manager.createSymbolicLink(at: root.appending(path: "elsewhere"), withDestinationURL: outside.appending(path: "applets"))

    #expect(throws: AppletImport.Refusal("The applet's folder is outside the repo.")) { try AppletImport.files(in: root, path: "elsewhere/pantry") }
  }

  @Test func aSymlinkWithAnIgnoredNameStillRefuses() throws {
    let root = try archive()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    try manager.createSymbolicLink(atPath: root.appending(path: "applets/pantry/link.png").path, withDestinationPath: "/etc/hosts")

    #expect(throws: AppletImport.Refusal.self) { try AppletImport.files(in: root, path: "applets/pantry") }
  }

  @Test func aHardLinkRefusesTheApplet() throws {
    let root = try archive()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    try manager.linkItem(at: root.appending(path: "build.sh"), to: root.appending(path: "applets/pantry/linked.swift"))

    #expect(throws: AppletImport.Refusal("linked.swift is a hard link.")) { try AppletImport.files(in: root, path: "applets/pantry") }
  }

  @Test func aFolderWithoutAManifestIsRefused() throws {
    let root = try archive()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    #expect(throws: AppletImport.Refusal("The folder has no applet.json.")) { try AppletImport.files(in: root, path: "applets") }
  }

  @Test func tooManyFilesAreRefused() throws {
    let root = try archive()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    for index in 0..<AppletImport.fileLimit { try Data().write(to: root.appending(path: "applets/pantry/Extra\(index).swift")) }

    #expect(throws: AppletImport.Refusal("The applet has more than 200 importable files.")) { try AppletImport.files(in: root, path: "applets/pantry") }
  }

  @Test func tooManyBytesAreRefused() throws {
    let root = try archive()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: root) } }

    try Data(count: AppletImport.byteLimit).write(to: root.appending(path: "applets/pantry/big.json"))

    #expect(throws: AppletImport.Refusal("The applet has more than 5 MiB of importable files.")) { try AppletImport.files(in: root, path: "applets/pantry") }
  }
}
