import CryptoKit
import Foundation
import Security
import Subprocess
import TheseusStorage

/// The `.app` that gives a library applet its Dock icon and its own process: a stub that loads the shell from the Theseus that wrote
/// it. The bundle is ad hoc signed and sandboxed, and its code hash is what the agent lets connect for the applet.
public enum AppletBundle {
  /// `bundle.json` beside the applet's folder: where its bundle is, its code hash, which the agent reads when the applet's process asks
  /// for its listener, and what the bundle was written from, so a later Theseus knows to write it again.
  public struct Record: Codable, Equatable, Sendable {
    /// The bundle's path.
    public var bundle: String
    /// The bundle's `CFBundleIdentifier`.
    public var bundleIdentifier: String
    /// The signed bundle's code directory hash, in hex.
    public var codeHash: String
    /// The path of the Theseus app the bundle loads its shell from.
    public var theseus: String
    /// Hashes of the stub's code, the entitlements and the Info.plist the bundle was written with.
    public var stub: String
    /// The SHA-256 of the entitlements the bundle was signed with.
    public var entitlements: String
    /// The SHA-256 of the bundle's Info.plist.
    public var info: String
    /// The SHA-256 of the bundle's icon file.
    public var icon: String

    /// The bundle's path as a URL.
    public var bundleURL: URL { URL(filePath: bundle, directoryHint: .isDirectory) }
  }

  /// What a bundle is written from.
  public struct Source: Sendable {
    /// The applet's library id.
    public var id: String
    /// The name the bundle shows in Finder and the Dock.
    public var name: String
    /// The Theseus app the stub loads the shell from.
    public var theseus: URL
    /// The signed stub executable to copy into the bundle.
    public var stub: URL
    /// The `.icns` file to copy into the bundle.
    public var icon: URL
    /// The bundle's `LSMinimumSystemVersion`.
    public var minimumSystemVersion: String
    /// The stub's alert when Theseus is gone. The stub has no strings of its own, so the bundle carries it.
    public var missingMessage: String
    /// Whether the applet was granted the internet capability, which its process gets only from the bundle's entitlements.
    public var internet: Bool

    /// Makes a source from its parts.
    public init(id: String, name: String, theseus: URL, stub: URL, icon: URL, minimumSystemVersion: String, missingMessage: String, internet: Bool) {
      self.id = id
      self.name = name
      self.theseus = theseus
      self.stub = stub
      self.icon = icon
      self.minimumSystemVersion = minimumSystemVersion
      self.missingMessage = missingMessage
      self.internet = internet
    }
  }

  /// Where Dock applet bundles go: `~/Applications/Theseus Applets`.
  public static let folder = URL.homeDirectory.appending(path: "Applications/Theseus Applets", directoryHint: .isDirectory)
  static let recordFilename = "bundle.json"
  static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

  /// The bundle identifier for the applet with library id `id`.
  public static func identifier(for id: String) -> String { "net.johnsolo.Theseus.applet.\(id)" }

  /// Where the agent stages a Dock applet's builds, the one folder of the user's the applet's process may read.
  public static func buildFolder(for id: String) -> URL { AppPaths.caches.appending(path: "DockApplets/\(id)", directoryHint: .isDirectory) }

  /// The library entry that holds an applet's folder.
  public static func entry(of folder: URL) -> URL { folder.standardizedFileURL.deletingLastPathComponent() }

  /// The library id of the applet in `folder`: its entry folder's name.
  public static func id(of folder: URL) -> String { entry(of: folder).lastPathComponent }

  /// The `bundle.json` file in a library entry.
  public static func recordFile(in entry: URL) -> URL { entry.appending(path: recordFilename) }

  /// A library entry with `bundle.json` is in the Dock, so it runs only in its own process.
  public static func isDocked(_ folder: URL) -> Bool {
    LocalArtifacts.isInLibrary(folder) && FileManager.default.fileExists(atPath: recordFile(in: entry(of: folder)).path)
  }

  /// The applet's record, nil for a library entry that has no bundle.
  public static func record(of folder: URL) throws -> Record? {
    do {
      return try JSONDecoder().decode(Record.self, from: Data(contentsOf: recordFile(in: entry(of: folder))))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  /// Makes a library entry for a new applet named `name`: a folder whose `applet.json` holds the name, less what a manifest's name may
  /// not hold, and nothing else. Its id is a slug of the name, with a number on a clash.
  public static func createEntry(named name: String, in library: URL = LocalArtifacts.library) throws -> URL {
    let id = slug(name) { FileManager.default.fileExists(atPath: library.appending(path: $0).path) }
    let folder = library.appending(path: "\(id)/applet", directoryHint: .isDirectory)

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try StoreFile(folder.appending(path: LocalArtifact.appletManifest)).write(LocalArtifact.Manifest(name: LocalArtifact.manifestName(name)))
    return folder.standardizedFileURL
  }

  /// Lowercase letters and digits joined by single hyphens, at most 40 characters; "applet" when nothing is left.
  public static func slug(_ name: String, isTaken: (String) -> Bool) -> String {
    let folded = name.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
    let words = folded.split { !(("a"..."z").contains($0) || ("0"..."9").contains($0)) }
    var base = String(words.joined(separator: "-").prefix(40))

    while base.hasSuffix("-") { base.removeLast() }

    if base.isEmpty { base = "applet" }

    var candidate = base
    var number = 2

    while isTaken(candidate) {
      candidate = "\(base)-\(number)"
      number += 1
    }

    return candidate
  }

  /// `<Name>.app` in `folder`, or `<Name> 2.app` and on when another applet's bundle has the name.
  public static func bundleURL(name: String, id: String, in folder: URL = AppletBundle.folder) -> URL {
    let cleaned = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespacesAndNewlines)
    let base = cleaned.isEmpty || cleaned.hasPrefix(".") ? id : cleaned
    var number = 1

    while true {
      let candidate = folder.appending(path: number == 1 ? "\(base).app" : "\(base) \(number).app", directoryHint: .isDirectory)
      let info = candidate.appending(path: "Contents/Info.plist")
      guard FileManager.default.fileExists(atPath: candidate.path) else { return candidate }

      if let plist = NSDictionary(contentsOf: info), plist["TheseusApplet"] as? String == id { return candidate }

      number += 1
    }
  }

  /// The bundle's Info.plist as XML, naming the applet and the Theseus that wrote it.
  public static func info(_ source: Source) throws -> Data {
    let plist: [String: Any] = [
      "CFBundleName": source.name,
      "CFBundleDisplayName": source.name,
      "CFBundleIdentifier": identifier(for: source.id),
      "CFBundleExecutable": "AppletStub",
      "CFBundleIconFile": "AppIcon",
      "CFBundlePackageType": "APPL",
      "CFBundleInfoDictionaryVersion": "6.0",
      "NSPrincipalClass": "NSApplication",
      "NSHighResolutionCapable": true,
      "LSMinimumSystemVersion": source.minimumSystemVersion,
      "TheseusApplet": source.id,
      "TheseusPath": source.theseus.standardizedFileURL.path,
      "TheseusMissing": source.missingMessage
    ]

    return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
  }

  /// The sandbox rules beyond the App Sandbox's: no opening URLs or starting processes, and the runners' denials of the login keychain,
  /// distributed notifications and services no applet needs. TCC stays reachable, since the shell's window pictures go through
  /// ScreenCaptureKit and an applet's grants are its own, not Theseus's.
  public static let sandboxRules = [
    "(deny lsopen)",
    "(deny process-fork)",
    "(deny process-exec* (subpath \"/\"))",
    "(deny mach-lookup (global-name \"com.apple.SecurityServer\") (global-name \"com.apple.securityd.xpc\"))",
    "(deny file-read* file-write* (home-subpath \"/Library/Keychains\") (subpath \"/Library/Keychains\"))",
    "(deny mach-lookup (global-name \"com.apple.distributed_notifications@Uv3\") (global-name \"com.apple.distributed_notifications@1v3\"))",
    "(deny mach-lookup (global-name \"com.apple.mediaremoted.xpc\") (global-name \"com.apple.quicklook.ThumbnailsAgent\") (global-name \"com.apple.AuthenticationServicesCore.AuthenticationServicesAgent\") (global-name \"com.apple.FSEvents\"))"
  ]

  /// The network rules of an applet without the internet capability: no connections, and none of the services proxies and certificate
  /// checks use.
  public static let offlineRules = [
    "(deny network-outbound (remote ip \"*:*\"))",
    "(deny mach-lookup (global-name \"com.apple.SystemConfiguration.configd\") (global-name \"com.apple.trustd.agent\") (global-name \"com.apple.ocspd\"))"
  ]

  /// The sandbox with no file access but reads of the Theseus bundle and the applet's build folder, the one Mach service that finds the
  /// agent, `sandboxRules`, and no network unless an internet grant allows all of it.
  public static func entitlements(_ source: Source) throws -> Data {
    var plist: [String: Any] = [
      "com.apple.security.app-sandbox": true,
      "com.apple.security.temporary-exception.mach-lookup.global-name": [AppletRendezvousNames.shells],
      "com.apple.security.temporary-exception.files.absolute-path.read-only": [source.theseus.standardizedFileURL.path + "/", buildFolder(for: source.id).standardizedFileURL.path + "/"],
      "com.apple.security.temporary-exception.sbpl": source.internet ? sandboxRules : sandboxRules + offlineRules
    ]

    if source.internet { plist["com.apple.security.network.client"] = true }

    return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
  }

  /// Whether a bundle written from `source` now would differ from the one `record` describes.
  public static func isStale(_ record: Record, for source: Source) throws -> Bool {
    try record.theseus != source.theseus.standardizedFileURL.path || record.stub != codeHash(of: source.stub)
      || record.entitlements != hash(entitlements(source)) || record.info != hash(info(source)) || record.icon != hash(Data(contentsOf: source.icon))
  }

  /// Writes the bundle at `bundle`, replacing what is there, signs it, records it in `bundle.json` beside the applet's folder and returns
  /// the record.
  public static func write(_ source: Source, at bundle: URL, folder: URL) async throws -> Record {
    let manager = FileManager.default
    let parent = bundle.deletingLastPathComponent()
    let staging = parent.appending(path: ".\(source.id)-\(UUID().uuidString).app", directoryHint: .isDirectory)
    let contents = staging.appending(path: "Contents", directoryHint: .isDirectory)
    let entitlementsFile = manager.temporaryDirectory.appending(path: "\(source.id)-\(UUID().uuidString).entitlements")
    let info = try info(source)
    let entitlements = try entitlements(source)
    defer {
      do {
        try manager.removeItem(at: entitlementsFile)
      } catch {
        log.error("Entitlements file not removed: \(error.localizedDescription, privacy: .public)")
      }
    }

    try manager.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
    try manager.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
    try manager.copyItem(at: source.stub, to: contents.appending(path: "MacOS/AppletStub"))
    try manager.copyItem(at: source.icon, to: contents.appending(path: "Resources/AppIcon.icns"))
    try info.write(to: contents.appending(path: "Info.plist"))
    try entitlements.write(to: entitlementsFile)

    do {
      try await run("/usr/bin/codesign", ["--force", "--sign", "-", "--entitlements", entitlementsFile.path, staging.path])

      if manager.fileExists(atPath: bundle.path) {
        _ = try manager.replaceItemAt(bundle, withItemAt: staging)
      } else {
        try manager.moveItem(at: staging, to: bundle)
      }
    } catch {
      if manager.fileExists(atPath: staging.path) { try manager.removeItem(at: staging) }

      throw error
    }

    // Finder and the Dock keep the old icon of a rewritten bundle until it is touched and registered again.
    try manager.setAttributes([.modificationDate: Date.now], ofItemAtPath: bundle.path)
    try await run(lsregister, ["-f", bundle.path])
    try manager.createDirectory(at: buildFolder(for: source.id), withIntermediateDirectories: true)

    let record = Record(
      bundle: bundle.standardizedFileURL.path, bundleIdentifier: identifier(for: source.id), codeHash: try codeHash(of: bundle),
      theseus: source.theseus.standardizedFileURL.path, stub: try codeHash(of: source.stub), entitlements: hash(entitlements), info: hash(info),
      icon: try hash(Data(contentsOf: source.icon))
    )
    let encoder = JSONEncoder()

    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(record).write(to: recordFile(in: entry(of: folder)), options: .atomic)
    return record
  }

  /// The code directory hash a `cdhash` requirement names, in hex.
  public static func codeHash(of url: URL) throws -> String {
    var code: SecStaticCode?
    var status = SecStaticCodeCreateWithPath(url as CFURL, [], &code)
    guard status == errSecSuccess, let code else { throw ToolFailure("\(url.path) has no code signature (\(status)).") }

    var info: CFDictionary?
    status = SecCodeCopySigningInformation(code, [], &info)
    guard status == errSecSuccess, let unique = (info as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else {
      throw ToolFailure("\(url.path)'s code hash could not be read (\(status)).")
    }

    return unique.map { String(format: "%02x", $0) }.joined()
  }

  public static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

  private static func run(_ tool: String, _ arguments: [String]) async throws {
    let finished = try await Subprocess.run(.path(.init(tool)), arguments: Arguments(arguments), output: .discarded, error: .string(limit: 1 << 16))
    guard case .exited(0) = finished.terminationStatus else {
      throw ToolFailure("\((tool as NSString).lastPathComponent) failed: \(finished.standardError.trimmingCharacters(in: .whitespacesAndNewlines))")
    }
  }
}
