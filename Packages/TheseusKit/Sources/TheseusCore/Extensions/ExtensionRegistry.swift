import Foundation

/// What Theseus knows of each native artifact folder that has loaded, by path: whether it is on, and what it last declared. It lives
/// outside projects, so a cloned repo cannot edit it.
public struct ExtensionRegistry: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable {
    public var enabled = true
    /// Set when the artifact crashed the runner, which also turns it off.
    public var crashed = false
    /// The sidebar lists the last build that loaded declared, so a window shows their segments before the artifact builds again.
    public var lists: [Mount] = []
    /// The hash of the manifest Theseus wrote or the user approved. Any other manifest opens on the approval page.
    public var manifestHash: String?

    public init(enabled: Bool = true, crashed: Bool = false, lists: [Mount] = [], manifestHash: String? = nil) {
      self.enabled = enabled
      self.crashed = crashed
      self.lists = lists
      self.manifestHash = manifestHash
    }
  }

  /// A Viewer tab or sidebar list as a build declared it.
  public struct Mount: Codable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var systemImage: String

    public init(id: String, title: String, systemImage: String) {
      self.id = id
      self.title = title
      self.systemImage = systemImage
    }
  }

  public var artifacts: [String: Entry] = [:]

  public init(artifacts: [String: Entry] = [:]) { self.artifacts = artifacts }

  /// Whether the artifact in `folder` may run, given the bytes of its manifest now, nil when it does not read.
  public func approval(of folder: URL, manifest: Data?) -> ExtensionApproval {
    guard let manifest, let entry = artifacts[folder.standardizedFileURL.path], entry.manifestHash == LocalArtifact.hash(manifest) else { return .unapproved }

    do {
      guard try JSONDecoder().decode(LocalArtifact.Manifest.self, from: manifest).grants.unknown.isEmpty else { return .unapproved }
    } catch {
      return .unapproved
    }

    if entry.crashed { return .crashed }

    return entry.enabled ? .on : .off
  }
}

/// Whether a native artifact may build and load. An unapproved one shows the approval page and builds nothing.
public enum ExtensionApproval: Equatable, Sendable {
  case unapproved, off, crashed, on
}

/// The registry's file in the library folder.
public struct ExtensionStore: Sendable {
  public let folder: URL

  public init(folder: URL) { self.folder = folder }

  public var registryFile: URL { folder.appending(path: "registry.json") }

  public func readRegistry() throws -> ExtensionRegistry { try decode(registryFile) ?? ExtensionRegistry() }

  public func writeRegistry(_ registry: ExtensionRegistry) throws { try write(registry, to: registryFile) }

  private func decode<Value: Decodable>(_ url: URL) throws -> Value? {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601

    do {
      return try decoder.decode(Value.self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  private func write(_ value: some Encodable, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(value).write(to: url, options: .atomic)
  }
}

/// Reads macOS crash reports (`.ips`): a JSON header line, then the JSON body.
public enum CrashReport {
  private struct Body: Decodable {
    struct Thread: Decodable {
      struct Frame: Decodable { var imageIndex: Int? }

      var triggered: Bool?
      var frames: [Frame]?
    }

    struct Image: Decodable {
      var uuid: String?
      var path: String?
    }

    var faultingThread: Int?
    var threads: [Thread]?
    var usedImages: [Image]?
  }

  /// The text of the newest report of `process` in `folder` written after `date`, or nil when there is none yet.
  public static func newest(in folder: URL, process: String, since date: Date) -> String? {
    let found: [URL]

    do {
      found = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])
    } catch {
      return nil
    }

    let dated = found.filter { $0.pathExtension == "ips" && $0.lastPathComponent.hasPrefix("\(process)-") }.compactMap { url -> (url: URL, date: Date)? in
      do {
        guard let modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, modified > date else { return nil }

        return (url, modified)
      } catch {
        return nil
      }
    }

    guard let newest = dated.max(by: { $0.date < $1.date }) else { return nil }

    do {
      return try String(contentsOf: newest.url, encoding: .utf8)
    } catch {
      log.error("Crash report \(newest.url.path, privacy: .public) not read: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// The UUIDs of the images with code on the crashed thread, or none when the text is no crash report.
  public static func crashedImages(in text: String) -> Set<UUID> {
    Set(faultingImages(in: text).compactMap { $0.uuid.flatMap(UUID.init(uuidString:)) })
  }

  /// Match by path as well as UUID, since an image's initializer can crash before the runner sends its UUID.
  public static func crashedExtensions(in text: String, images: [String: String], dylibs: [String: String]) -> Set<String> {
    Set(faultingImages(in: text).compactMap { image in
      let known = image.uuid.flatMap { images[$0.uppercased()] }
      return known ?? image.path.flatMap { dylibs[URL(filePath: $0).resolvingSymlinksInPath().path] }
    })
  }

  private static func faultingImages(in text: String) -> [Body.Image] {
    guard let newline = text.firstIndex(of: "\n") else { return [] }

    let body: Body

    do {
      body = try JSONDecoder().decode(Body.self, from: Data(text[text.index(after: newline)...].utf8))
    } catch {
      return []
    }

    let threads = body.threads ?? []
    let images = body.usedImages ?? []
    guard let crashed = body.faultingThread.flatMap({ threads.indices.contains($0) ? threads[$0] : nil }) ?? threads.first(where: { $0.triggered == true }) else { return [] }

    return (crashed.frames ?? []).compactMap { frame in
      frame.imageIndex.flatMap { images.indices.contains($0) ? images[$0] : nil }
    }
  }
}
