import Foundation
import Testing
@testable import TheseusCore

@Suite struct AppletLinkTests {
  @Test func readsHostRepositoryPathAndRef() throws {
    let link = try #require(AppletLink(URL(string: "applet://GitHub.com/someone/applets/kitchen/pantry?ref=v1.2")!))

    #expect(link.host == "github.com")
    #expect(link.repository == "someone/applets")
    #expect(link.path == "kitchen/pantry")
    #expect(link.ref == "v1.2")
    #expect(link.address == "applet://github.com/someone/applets/kitchen/pantry")
    #expect(link.remote == URL(string: "https://github.com/someone/applets"))
    #expect(link.id.count == 16)
    #expect(link.folder.lastPathComponent == "applet")
  }

  @Test func theRepoRootNeedsNoPathAndRefIsOptional() throws {
    let link = try #require(AppletLink(URL(string: "applet://github.com/someone/pantry")!))

    #expect(link.path.isEmpty)
    #expect(link.ref == nil)
  }

  @Test func aGitSuffixEndsTheRepository() throws {
    let nested = try #require(AppletLink(URL(string: "applet://gitlab.com/group/sub/applets.git/kitchen/pantry?ref=v1")!))

    #expect(nested.repository == "group/sub/applets.git")
    #expect(nested.path == "kitchen/pantry")
    #expect(nested.remote == URL(string: "https://gitlab.com/group/sub/applets.git"))

    let single = try #require(AppletLink(URL(string: "applet://git.example.org/pantry.git")!))

    #expect(single.repository == "pantry.git")
    #expect(single.path.isEmpty)
  }

  @Test func idIgnoresRefAndRepositoryCase() throws {
    let first = try #require(AppletLink(URL(string: "applet://github.com/Someone/Applets/pantry?ref=main")!))
    let second = try #require(AppletLink(URL(string: "applet://github.com/someone/applets/pantry")!))
    let other = try #require(AppletLink(URL(string: "applet://github.com/someone/applets/timers")!))
    let elsewhere = try #require(AppletLink(URL(string: "applet://codeberg.org/someone/applets/pantry")!))

    #expect(first.id == second.id)
    #expect(first.id != other.id)
    #expect(first.id != elsewhere.id)
  }

  @Test func comparesRepositoryAndFolderBeforeReusingAnInstall() throws {
    let link = try #require(AppletLink(URL(string: "applet://github.com/Someone/Applets/Pantry?ref=main")!))

    #expect(link.matchesAddress("applet://github.com/someone/applets/Pantry"))
    #expect(!link.matchesAddress("applet://github.com/someone/applets/pantry"))
    #expect(!link.matchesAddress("applet://github.com/another/applets/Pantry"))
    #expect(!link.matchesAddress("applet://gitlab.com/Someone/Applets/Pantry"))
    #expect(!link.matchesAddress("applet://github.com/someone/applets/Pantry?ref=main"))
  }

  @Test(arguments: [
    "https://github.com/someone/applets",
    "applet://github.com/someone",
    "applet://github.com/someone/applets/../secrets",
    "applet://github.com/someone/applets/a%2Fb",
    "applet://github.com/someone/applets//pantry",
    "applet://github.com/.git/pantry",
    "applet://github.com:8443/someone/applets",
    "applet://someone@github.com/someone/applets",
    "applet://localhost/someone/applets",
    "applet://intranet/someone/applets",
    "applet://nas.local/someone/applets",
    "applet://192.168.1.10/someone/applets",
    "applet://[::1]/someone/applets",
    "applet://-bad.example.com/someone/applets",
    "applet://github.com/someone/applets?ref=--upload-pack",
    "applet://github.com/someone/applets?ref=a..b",
    "applet://github.com/someone/applets?ref=",
    "applet://github.com/someone/applets?ref=refs/pull/1/head",
    "applet://github.com/someone/applets?ref=0123456789abcdef0123456789abcdef01234567",
    "applet://github.com/someone/applets?ref=release/./stable",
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

    let source = AppletSource(address: "applet://github.com/someone/applets", ref: nil, commit: "0123456789abcdef", resolvedRef: "refs/heads/main", isDefaultBranch: true)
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

    let source = AppletSource(address: "applet://github.com/someone/applets", ref: nil, commit: "0123456789abcdef", resolvedRef: "refs/heads/main", isDefaultBranch: true)
    try source.write(in: entry)

    #expect(try AppletSource.read(appletFolder: applet, library: library) == source)
    #expect(try AppletSource.read(appletFolder: entry, library: library) == nil)
  }
}

@Suite struct AppletDownloadTests {
  private let manager = FileManager.default

  /// A repository on `main` with an annotated tag `v1`, holding `applets/pantry` and a file beside it too large to import. It serves
  /// fetches without file contents, as GitHub and GitLab do, so checkout fetches the folder's files on its own.
  private func fixture(_ extra: (URL) throws -> Void = { _ in }) throws -> URL {
    let repo = manager.temporaryDirectory.appending(path: "AppletDownloadTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    let applet = repo.appending(path: "applets/pantry", directoryHint: .isDirectory)

    try manager.createDirectory(at: applet, withIntermediateDirectories: true)
    try Data(#"{"name": "Pantry"}"#.utf8).write(to: applet.appending(path: "applet.json"))
    try Data("struct Main {}".utf8).write(to: applet.appending(path: "Main.swift"))
    try Data(count: AppletImport.byteLimit + 1).write(to: repo.appending(path: "unrelated.json"))
    try extra(applet)

    try git(["init", "-q", "-b", "main"], in: repo)
    try git(["config", "uploadpack.allowFilter", "true"], in: repo)
    try commit(repo, message: "Pantry")
    try git(["tag", "-a", "v1", "-m", "First"], in: repo)
    return repo
  }

  private func commit(_ repo: URL, message: String) throws {
    try git(["add", "-A"], in: repo)
    try git(["commit", "-q", "-m", message], in: repo)
  }

  @discardableResult
  private func git(_ arguments: [String], in folder: URL) throws -> String {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(filePath: "/usr/bin/git")
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.environment = ["HOME": "/var/empty", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_AUTHOR_NAME": "Test", "GIT_AUTHOR_EMAIL": "test@localhost",
                           "GIT_COMMITTER_NAME": "Test", "GIT_COMMITTER_EMAIL": "test@localhost"]
    process.standardOutput = output
    try process.run()

    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func link(_ address: String = "applet://github.com/someone/applets/applets/pantry") throws -> AppletLink { try #require(AppletLink(URL(string: address)!)) }

  private func stage(_ link: AppletLink, from repo: URL) async throws -> AppletDownload.Staged {
    let download = AppletDownload { _ in repo }
    return try await download.stage(link, source: try await download.source(of: link))
  }

  @Test func resolvesTheDefaultBranch() async throws {
    let repo = try fixture()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    let source = try await AppletDownload { _ in repo }.source(of: try link())

    #expect(source.commit == (try git(["rev-parse", "HEAD"], in: repo)))
    #expect(source.resolvedRef == "refs/heads/main")
    #expect(source.isDefaultBranch)
  }

  @Test func resolvesAnAnnotatedTagToItsCommit() async throws {
    let repo = try fixture()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    let tagged = try link("applet://github.com/someone/applets/applets/pantry?ref=v1")
    let source = try await AppletDownload { _ in repo }.source(of: tagged)

    #expect(source.commit == (try git(["rev-parse", "HEAD"], in: repo)))
    #expect(source.ref == "v1")
    #expect(source.resolvedRef == "refs/tags/v1")
    #expect(!source.isDefaultBranch)
    #expect(!source.matchesRef(of: AppletSource(address: tagged.address, ref: "v1", commit: source.commit, resolvedRef: "refs/heads/v1", isDefaultBranch: false)))
  }

  @Test func refusesAMissingRef() async throws {
    let repo = try fixture()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    let missing = try link("applet://github.com/someone/applets/applets/pantry?ref=release")
    await #expect(throws: AppletImport.Refusal.self) { try await AppletDownload { _ in repo }.source(of: missing) }
  }

  @Test func checksOutOnlyTheAppletsImportableFiles() async throws {
    let repo = try fixture { applet in try Data("png".utf8).write(to: applet.appending(path: "icon.png")) }
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    let pantry = try link("applet://gitlab.com/group/sub/applets.git/applets/pantry")
    let staged = try await stage(pantry, from: repo)
    defer { #expect(throws: Never.self) { try manager.removeItem(at: staged.staging) } }

    #expect(staged.commit == (try git(["rev-parse", "HEAD"], in: repo)))
    #expect(!manager.fileExists(atPath: staged.root.appending(path: "unrelated.json").path))
    #expect(!manager.fileExists(atPath: staged.root.appending(path: "applets/pantry/icon.png").path))
    #expect(try AppletImport.files(in: staged.root, path: pantry.path) == ["Main.swift", "applet.json"])
  }

  @Test func aSymlinkIsRefusedBeforeCheckout() async throws {
    let repo = try fixture { applet in try manager.createSymbolicLink(atPath: applet.appending(path: "hosts.swift").path, withDestinationPath: "/etc/hosts") }
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    await #expect(throws: AppletImport.Refusal("The applet's folder holds a symbolic link or submodule.")) { try await stage(try link(), from: repo) }
  }

  @Test func aSubmoduleIsRefusedBeforeCheckout() async throws {
    let repo = try fixture()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    try git(["update-index", "--add", "--cacheinfo", "160000,\(try git(["rev-parse", "HEAD"], in: repo)),applets/pantry/vendor"], in: repo)
    try git(["commit", "-q", "-m", "Vendor"], in: repo)

    await #expect(throws: AppletImport.Refusal("The applet's folder holds a symbolic link or submodule.")) { try await stage(try link(), from: repo) }
  }

  @Test func anOversizedAppletIsRefusedOnImport() async throws {
    let repo = try fixture { applet in try Data(count: AppletImport.byteLimit + 1).write(to: applet.appending(path: "large.json")) }
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    let pantry = try link()
    let staged = try await stage(pantry, from: repo)
    defer { #expect(throws: Never.self) { try manager.removeItem(at: staged.staging) } }

    #expect(throws: AppletImport.Refusal("The applet has more than 5 MiB of importable files.")) { try AppletImport.files(in: staged.root, path: pantry.path) }
  }

  @Test func aDownloadPastTheLimitIsRefused() async throws {
    var noise = [UInt8](repeating: 0, count: 4 << 20)
    arc4random_buf(&noise, noise.count)
    let repo = try fixture { applet in try Data(noise).write(to: applet.appending(path: "noise.json")) }
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    let pantry = try link()
    let download = AppletDownload(remote: { _ in repo }, downloadLimit: 1 << 20)
    let source = try await download.source(of: pantry)

    await #expect(throws: AppletImport.Refusal("The download passed 1 MiB.")) { try await download.stage(pantry, source: source) }
  }

  @Test func aRefThatMovedIsRefused() async throws {
    let repo = try fixture()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    let pantry = try link()
    let download = AppletDownload { _ in repo }
    let source = try await download.source(of: pantry)

    try Data("struct Later {}".utf8).write(to: repo.appending(path: "applets/pantry/Later.swift"))
    try commit(repo, message: "Later")

    await #expect(throws: AppletImport.Refusal("The branch or tag moved while the applet downloaded. Open the link again.")) { try await download.stage(pantry, source: source) }
  }

  @Test func aMissingFolderIsRefused() async throws {
    let repo = try fixture()
    defer { #expect(throws: Never.self) { try manager.removeItem(at: repo) } }

    await #expect(throws: AppletImport.Refusal("The repository has no folder applets/timers.")) {
      try await stage(try link("applet://github.com/someone/applets/applets/timers"), from: repo)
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
