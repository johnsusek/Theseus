import AppKit
import AppletHost
import TheseusCore
import TheseusUI

/// The applets' bundles in ~/Applications/Theseus Applets, which the agent writes from Theseus.app's stub and the manifest's icon. At
/// launch it writes again every bundle that this Theseus would write differently; one the person deleted is made again only when they
/// open the applet from Theseus's File > Open Theseus Applet.
@MainActor
final class AppletBundles {
  private let theseus: URL
  private unowned let host: DockHost
  /// The bundle write running for each applet id, which the next one for that applet waits on.
  private var writes: [String: Task<Bool, Error>] = [:]

  init(theseus: URL, host: DockHost) {
    self.theseus = theseus
    self.host = host
  }

  /// The manifest's name, or the library id when the manifest does not read.
  static func name(of folder: URL) -> String {
    do {
      return try LocalArtifact.read(folder).manifest.name
    } catch {
      log.error("Applet manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return AppletBundle.id(of: folder)
    }
  }

  func rewriteStale() async {
    for folder in LocalArtifacts.libraryFolders().filter(AppletBundle.isDocked) {
      do {
        if try await rewrite(folder, icns: drawIcon(of: folder).icns) { log.notice("Applet bundle of \(folder.path, privacy: .public) written again") }
      } catch {
        log.error("Applet \(folder.path, privacy: .public) not prepared: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// The applet's bundle, written first when it is missing, for Theseus to open.
  func bundle(of folder: URL) async throws -> URL {
    var record = try AppletBundle.record(of: folder)

    if record.map({ !FileManager.default.fileExists(atPath: $0.bundle) }) ?? true {
      let source = try source(for: folder, icns: drawIcon(of: folder).icns)

      try FileManager.default.createDirectory(at: AppletBundle.folder, withIntermediateDirectories: true)
      record = try await AppletBundle.write(source, at: record?.bundleURL ?? AppletBundle.bundleURL(name: source.name, id: source.id), folder: folder)
    }

    guard let record else { throw ToolFailure("The applet's bundle was not written.") }

    return record.bundleURL
  }

  /// Opens the applet from the agent, for Claude's `build`. The agent is never the active app, so the applet may open behind the one in
  /// front.
  func open(_ folder: URL) async throws {
    try await NSWorkspace.shared.openApplication(at: try await bundle(of: folder), configuration: NSWorkspace.OpenConfiguration())
  }

  /// The applet's manifest changed: a bundle this Theseus would write differently, such as for a new `symbol` or `tint`, is written
  /// again, which records the new code hash for the host's next listener, and the running applet's Dock tile is set. Returns what is
  /// wrong with the symbol or tint, whose icon is then the template's.
  func updateIcon(of folder: URL) async throws -> [String] {
    let drawn = try drawIcon(of: folder)
    guard try await rewrite(folder, icns: drawn.icns) else { return drawn.problems }

    let id = AppletBundle.id(of: folder)

    if host.isConnected(id) { try host.setIcon(id, drawn.icns) }

    return drawn.problems
  }

  /// The icon the applet's manifest asks for, as icns, and what is wrong with its symbol or tint, which is logged and gives the template.
  private func drawIcon(of folder: URL) throws -> (icns: Data, problems: [String]) {
    var manifest = LocalArtifact.Manifest(name: "")

    do {
      manifest = try ManifestCheck(folder: folder).manifest
    } catch {
      log.error("Applet manifest in \(folder.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
    }

    let (look, problems) = AppletIcon.look(for: manifest)

    for problem in problems { log.error("Applet \(AppletBundle.id(of: folder), privacy: .public) icon: \(problem, privacy: .public)") }

    return (try AppletIcon.icns(look), problems)
  }

  /// The applet's grants changed: its bundle is written again with the entitlements they give.
  func grantsChanged(of folder: URL) async throws { _ = try await rewrite(folder, icns: drawIcon(of: folder).icns) }

  /// Writes the applet's existing bundle again when this Theseus would write it differently, after any write for the same applet ends,
  /// and returns whether it did. A running applet whose entitlements change quits first and opens again after, since its process has
  /// the network only if it started with it.
  private func rewrite(_ folder: URL, icns: Data) async throws -> Bool {
    let id = AppletBundle.id(of: folder)
    let previous = writes[id]
    let write = Task { () async throws -> Bool in
      if let previous { _ = await previous.result }

      guard let record = try AppletBundle.record(of: folder), FileManager.default.fileExists(atPath: record.bundle) else { return false }

      let source = try source(for: folder, icns: icns)
      guard try AppletBundle.isStale(record, for: source) else { return false }

      var restart = false

      if try record.entitlements != AppletBundle.hash(AppletBundle.entitlements(source)) { restart = try await quit(folder, record: record) }

      _ = try await AppletBundle.write(source, at: record.bundleURL, folder: folder)

      if restart { try await open(folder) }

      return true
    }

    writes[id] = write
    defer { if writes[id] == write { writes[id] = nil } }

    return try await write.value
  }

  /// Quits the applet's process when one runs, connected to the host or not, and waits for it to end, since opening the bundle while
  /// the old process exits brings that process back to the front instead of starting a new one. Returns whether one ran.
  private func quit(_ folder: URL, record: AppletBundle.Record) async throws -> Bool {
    let processes = NSRunningApplication.runningApplications(withBundleIdentifier: record.bundleIdentifier)
    guard !processes.isEmpty else { return false }

    let id = AppletBundle.id(of: folder)

    if host.isConnected(id) {
      await host.quit(id)
    } else {
      for process in processes { process.terminate() }
    }

    if try await ended(processes, within: .seconds(5)) { return true }

    log.error("Applet \(id, privacy: .public) did not quit; forcing it")
    for process in processes { process.forceTerminate() }

    guard try await ended(processes, within: .seconds(2)) else { throw ToolFailure(String(localized: .appletBundleNotQuit(name: Self.name(of: folder)))) }

    return true
  }

  private func ended(_ processes: [NSRunningApplication], within limit: Duration) async throws -> Bool {
    let deadline = ContinuousClock.now + limit

    while processes.contains(where: { !$0.isTerminated }) {
      guard ContinuousClock.now < deadline else { return false }

      try await Task.sleep(for: .milliseconds(100))
    }

    return true
  }

  /// What the applet's bundle is written from now: Theseus.app's stub, and the manifest's icon or the template's.
  private func source(for folder: URL, icns: Data) throws -> AppletBundle.Source {
    let stub = theseus.appending(path: "Contents/Resources/AppletStub")
    guard FileManager.default.fileExists(atPath: stub.path) else { throw ToolFailure("Theseus has no AppletStub in its Resources.") }

    let icon = FileManager.default.temporaryDirectory.appending(path: "\(AppletBundle.id(of: folder))-AppIcon.icns")

    try icns.write(to: icon)

    let info = Bundle(url: theseus)?.infoDictionary

    return AppletBundle.Source(
      id: AppletBundle.id(of: folder), name: Self.name(of: folder), theseus: theseus, stub: stub, icon: icon,
      minimumSystemVersion: info?["LSMinimumSystemVersion"] as? String ?? "26.0",
      missingMessage: String(localized: .appletBundleTheseusMissing(path: theseus.path)),
      internet: host.grants(of: folder).allows(.internet)
    )
  }
}
