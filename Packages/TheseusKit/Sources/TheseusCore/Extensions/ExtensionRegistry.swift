import Foundation

/// What the user decided about each extension folder, by path. It lives outside projects, so a cloned repo cannot approve itself.
public struct ExtensionRegistry: Codable, Equatable, Sendable {
  public struct Entry: Codable, Equatable, Sendable {
    public var approvedAt: Date
    public var enabled = true
    /// Set when the extension crashed Theseus, which also turns it off.
    public var crashed = false
    /// `Main.name` from the last build that loaded, for lists and notices while the extension is not running.
    public var name: String?

    public init(approvedAt: Date, enabled: Bool = true, crashed: Bool = false, name: String? = nil) {
      self.approvedAt = approvedAt
      self.enabled = enabled
      self.crashed = crashed
      self.name = name
    }
  }

  public var extensions: [String: Entry] = [:]

  public init(extensions: [String: Entry] = [:]) { self.extensions = extensions }

  public func approval(of folder: URL) -> ExtensionApproval {
    guard let entry = extensions[folder.standardizedFileURL.path] else { return .needsApproval }

    if entry.crashed { return .crashed }

    return entry.enabled ? .on : .off
  }
}

/// Whether an extension may build and load.
public enum ExtensionApproval: Equatable, Sendable {
  case needsApproval, off, crashed, on
}

/// The builds loaded in one launch by Mach-O UUID, so a crash report, which redacts image paths, can name the extension that crashed.
public struct ExtensionImages: Codable, Equatable, Sendable {
  public var launchedAt: Date
  /// Folder paths by uppercase UUID string.
  public var folders: [String: String] = [:]

  public init(launchedAt: Date, folders: [String: String] = [:]) {
    self.launchedAt = launchedAt
    self.folders = folders
  }
}

/// The crash guard's files in the app-wide extensions folder: the registry, the load marker and the images of the running launch.
public struct ExtensionStore: Sendable {
  public let folder: URL

  public init(folder: URL) { self.folder = folder }

  public var registryFile: URL { folder.appending(path: "registry.json") }
  /// The folders being loaded now, one path a line. A line left at launch names an extension that crashed while loading.
  public var markerFile: URL { folder.appending(path: "loading") }
  public var imagesFile: URL { folder.appending(path: "images.json") }

  public func readRegistry() throws -> ExtensionRegistry { try decode(registryFile) ?? ExtensionRegistry() }

  public func writeRegistry(_ registry: ExtensionRegistry) throws { try write(registry, to: registryFile) }

  public func readImages() throws -> ExtensionImages? { try decode(imagesFile) }

  public func writeImages(_ images: ExtensionImages) throws { try write(images, to: imagesFile) }

  public func readMarker() throws -> [String] {
    do {
      return try String(contentsOf: markerFile, encoding: .utf8).split(separator: "\n").map(String.init)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    }
  }

  public func writeMarker(_ paths: [String]) throws {
    guard !paths.isEmpty else {
      do {
        return try FileManager.default.removeItem(at: markerFile)
      } catch CocoaError.fileNoSuchFile {
        return
      }
    }

    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(paths.joined(separator: "\n").utf8).write(to: markerFile, options: .atomic)
  }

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

    struct Image: Decodable { var uuid: String? }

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

    return Set((crashed.frames ?? []).compactMap { frame in
      frame.imageIndex.flatMap { images.indices.contains($0) ? images[$0].uuid : nil }.flatMap(UUID.init(uuidString:))
    })
  }
}
