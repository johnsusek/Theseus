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
        guard let record = try AppletBundle.record(of: folder), FileManager.default.fileExists(atPath: record.bundle) else { continue }

        let source = try source(for: folder, icns: drawIcon(of: folder).icns)

        if try AppletBundle.isStale(record, for: source) {
          _ = try await AppletBundle.write(source, at: record.bundleURL, folder: folder)
          log.notice("Applet bundle \(record.bundle, privacy: .public) written again")
        }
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

  /// The applet's manifest `symbol` or `tint` changed: writes the new icon into the bundle, signs it again, which records the new code
  /// hash for the host's next listener, and sets the running applet's Dock tile. Does nothing when the icon is the one the bundle has.
  /// Returns what is wrong with the symbol or tint, whose icon is then the template's.
  func updateIcon(of folder: URL) async throws -> [String] {
    let drawn = try drawIcon(of: folder)
    guard let record = try AppletBundle.record(of: folder), FileManager.default.fileExists(atPath: record.bundle) else { return drawn.problems }

    let source = try source(for: folder, icns: drawn.icns)
    guard try AppletBundle.isStale(record, for: source) else { return drawn.problems }

    _ = try await AppletBundle.write(source, at: record.bundleURL, folder: folder)

    let id = AppletBundle.id(of: folder)

    if host.isConnected(id) { try host.setIcon(id, try Data(contentsOf: source.icon)) }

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
      missingMessage: String(localized: .appletBundleTheseusMissing(path: theseus.path))
    )
  }
}
