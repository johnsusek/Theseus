import Darwin
import Foundation
import UniformTypeIdentifiers

/// What the app does with a request: answer it, or keep it open as a change-event stream.
public enum ArtifactReply: Equatable, Sendable {
  case response(status: Int, type: String, body: Data)
  case asset(type: String, size: Int64, handle: FileHandle?)
  case events

  private static let reasons = [200: "OK", 204: "No Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 500: "Internal Server Error"]

  public static func status(_ code: Int) -> ArtifactReply { .response(status: code, type: "text/plain; charset=utf-8", body: code == 204 ? Data() : Data((reasons[code] ?? "").utf8)) }
}

/// Routes requests for one artifact folder: its files, and the data bridge under `/_data/`.
///
/// - `GET /_data/<name>.json` reads a JSON file at the top of the folder, `PUT` replaces it with a valid JSON body. A `<name>.md`
///   markdown file works the same with a UTF-8 body, and so does a record, `<collection>/<id>.json`.
/// - `GET /_data/events` streams a `change` event whenever a file in the folder changes.
public enum ArtifactRoutes {
  public static func reply(method: String, path: String, body: Data, folder: URL) -> ArtifactReply {
    if path.hasPrefix("/_data/") { return data(method: method, name: String(path.dropFirst("/_data/".count)), body: body, folder: folder) }

    guard ["GET", "HEAD"].contains(method) else { return .status(405) }

    let relative = path.hasSuffix("/") ? path + "index.html" : path
    let parts = relative.split(separator: "/")
    guard !relative.utf8.contains(0), !parts.contains(where: { $0.hasPrefix(".") }) else { return .status(404) }

    let file = parts.reduce(folder) { $0.appending(path: String($1)) }
    let asset: (handle: FileHandle, size: Int64)

    do {
      let root = try canonicalPath(folder)
      let resolved = try canonicalPath(file)
      let prefix = root == "/" ? root : root + "/"
      guard resolved.hasPrefix(prefix),
            !resolved.dropFirst(prefix.count).split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return .status(404) }

      asset = try openRegularFile(resolved)
    } catch CocoaError.fileReadNoSuchFile {
      return .status(404)
    } catch {
      log.error("Artifact file not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return .status(404)
    }

    let type = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    return .asset(type: type.hasPrefix("text/") ? type + "; charset=utf-8" : type, size: asset.size, handle: method == "GET" ? asset.handle : nil)
  }

  /// The file in `folder` that a data name names: `notes.json` or `notes.md` at the top (letters, digits, `_` and `-` before `.json`
  /// or `.md`), or a record such as `items/0j3k8q2a7m.json` one folder down.
  public static func dataFile(_ name: String, in folder: URL) -> URL? {
    if record(name) != nil { return folder.appending(path: name) }

    let suffix = [".json", ".md"].first { name.hasSuffix($0) } ?? ""
    let stem = name.dropLast(suffix.count)
    guard name.caseInsensitiveCompare(LocalArtifact.manifestFilename) != .orderedSame,
          !suffix.isEmpty, !stem.isEmpty, stem.allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }) else { return nil }

    return folder.appending(path: name)
  }

  /// The collection and id of a record's data name, `<collection>/<id>.json`, nil for any other name.
  public static func record(_ name: String) -> (collection: String, id: String)? {
    let parts = name.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 2, isCollection(String(parts[0])), parts[1].hasSuffix(".json"), isRecordName(parts[1].dropLast(5)) else { return nil }

    return (String(parts[0]), String(parts[1].dropLast(5)))
  }

  /// Whether `name` can name a collection: a record name other than `attachments`, which holds the files the person handed the app.
  public static func isCollection(_ name: String) -> Bool { name != "attachments" && isRecordName(name) }

  /// Lowercase letters, digits, `-` and `_`, at most 64 characters: what collection names and record ids are made of.
  public static func isRecordName(_ name: some StringProtocol) -> Bool {
    !name.isEmpty && name.utf8.count <= 64 && name.utf8.allSatisfy { (0x61...0x7a).contains($0) || (0x30...0x39).contains($0) || $0 == 0x2d || $0 == 0x5f }
  }

  /// Throws unless `data` is what the data file `name` holds: JSON for a `.json` file, UTF-8 text for a `.md` file.
  public static func checkContents(_ data: Data, of name: String) throws {
    guard name.hasSuffix(".md") else {
      _ = try JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed)
      return
    }

    guard String(validating: data, as: UTF8.self) != nil else { throw ToolFailure("\(name) is not UTF-8 text.") }
  }

  /// The other names in `names` that reach the same file as `name`, as `Notes.json` does `notes.json` on a case-insensitive volume.
  public static func aliases(of name: String, among names: some Sequence<String>, in folder: URL) -> Set<String> {
    var target = stat()
    guard lstat(folder.appending(path: name).path, &target) == 0 else { return [] }

    return Set(names.filter { other in
      var info = stat()
      guard other != name, other.caseInsensitiveCompare(name) == .orderedSame, lstat(folder.appending(path: other).path, &info) == 0 else { return false }

      return info.st_dev == target.st_dev && info.st_ino == target.st_ino
    })
  }

  public struct Snapshot: Equatable, Sendable {
    public var files: [String: Data] = [:]
    public var failures: [String: String] = [:]
    public var listingFailure: String?

    public init() {}

    /// The snapshot with the named data files read again and the named collections listed again. Other names are left out, and a
    /// folder that could not be listed before is read whole.
    public func reading(_ names: Set<String>, in folder: URL) -> Snapshot {
      guard listingFailure == nil else { return ArtifactRoutes.dataFiles(in: folder, keeping: self) }

      var updated = self

      for name in names {
        if ArtifactRoutes.dataFile(name, in: folder) != nil {
          ArtifactRoutes.read(name, in: folder, into: &updated, keeping: self)
        } else if ArtifactRoutes.isCollection(name) {
          ArtifactRoutes.readCollection(name, in: folder, into: &updated, keeping: self)
        }
      }

      return updated
    }

    /// The names whose bytes or read failure differ from `previous`.
    public func changedNames(from previous: Snapshot) -> Set<String> {
      Set(files.keys).union(failures.keys).union(previous.files.keys).union(previous.failures.keys).filter { name in
        files[name] != previous.files[name] || failures[name] != previous.failures[name]
      }
    }
  }

  /// Preserves the last readable bytes for files whose read fails. A successful listing can confirm removals.
  public static func dataFiles(in folder: URL, keeping previous: Snapshot = Snapshot()) -> Snapshot {
    let names: [String]

    do {
      names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch {
      var snapshot = previous
      snapshot.listingFailure = error.localizedDescription
      return snapshot
    }

    var snapshot = Snapshot()

    for name in names {
      if dataFile(name, in: folder) != nil {
        read(name, in: folder, into: &snapshot, keeping: previous)
      } else if isCollection(name) {
        readCollection(name, in: folder, into: &snapshot, keeping: previous)
      }
    }

    return snapshot
  }

  /// Puts the data file's bytes in `snapshot`, or its read failure beside the bytes `previous` held.
  public static func read(_ name: String, in folder: URL, into snapshot: inout Snapshot, keeping previous: Snapshot) {
    do {
      snapshot.files[name] = try readData(name, in: folder)
      snapshot.failures[name] = nil
    } catch {
      snapshot.files[name] = previous.files[name]
      snapshot.failures[name] = error.localizedDescription
    }
  }

  /// Replaces the collection's records in `snapshot` with those in its folder now. A folder that cannot be listed keeps the records
  /// `previous` held, with the failure under the collection's name; a missing folder, or a name that is no folder, has none.
  public static func readCollection(_ collection: String, in folder: URL, into snapshot: inout Snapshot, keeping previous: Snapshot) {
    let prefix = collection + "/"
    let names: [String]

    snapshot.files = snapshot.files.filter { !$0.key.hasPrefix(prefix) }
    snapshot.failures = snapshot.failures.filter { !$0.key.hasPrefix(prefix) && $0.key != collection }

    do {
      guard try isDirectory(folder.appending(path: collection).path) else { return }

      names = try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: collection).path)
    } catch CocoaError.fileReadNoSuchFile {
      return
    } catch {
      for (name, data) in previous.files where name.hasPrefix(prefix) { snapshot.files[name] = data }

      snapshot.failures[collection] = error.localizedDescription
      return
    }

    for name in names.map({ prefix + $0 }) where record(name) != nil {
      read(name, in: folder, into: &snapshot, keeping: previous)
    }
  }

  /// Whether the path is a directory and no link, false when nothing is there.
  private static func isDirectory(_ path: String) throws -> Bool {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      if errno == ENOENT { return false }

      throw fileAccessError(errno)
    }

    return info.st_mode & S_IFMT == S_IFDIR
  }

  public static func readData(_ name: String, in folder: URL) throws -> Data? {
    guard dataFile(name, in: folder) != nil else { throw ToolFailure("\(name) is not a data file name.") }

    do {
      let root = try canonicalPath(folder)
      let data = try readRegularFile(URL(filePath: root, directoryHint: .isDirectory).appending(path: name).path)
      try checkContents(data, of: name)
      return data
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    }
  }

  private static func canonicalPath(_ file: URL) throws -> String {
    guard let path = realpath(file.path, nil) else { throw fileAccessError(errno) }

    defer { free(path) }
    return String(cString: path)
  }

  private static func fileAccessError(_ error: Int32) -> any Error {
    if error == ENOENT || error == ENOTDIR { return CocoaError(.fileReadNoSuchFile) }

    return POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
  }

  private static func openRegularFile(_ path: String) throws -> (handle: FileHandle, size: Int64) {
    let descriptor = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
    guard descriptor >= 0 else { throw fileAccessError(errno) }

    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    var info = stat()
    guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw ToolFailure("The artifact path does not name a regular file.") }

    return (handle, info.st_size)
  }

  private static func readRegularFile(_ path: String) throws -> Data {
    try openRegularFile(path).handle.readToEnd() ?? Data()
  }

  /// Checks that the value edited is still readable and current before atomically replacing it; a nil body removes the file.
  public static func saveData(_ name: String, _ body: Data?, replacing expected: Data?, in folder: URL) throws {
    let current = try readData(name, in: folder)
    guard current == expected || current == body else { throw ToolFailure("\(name) changed on disk.") }

    if current != body { try replaceData(name, body, in: folder) }
  }

  /// Replaces several data files as one change: every file must still hold its `expected` value (nil for a missing file) or already
  /// hold its new one, and a nil body removes the file. A failed write puts back the files written before it; when that fails too,
  /// the error names the files left changed.
  public static func saveBatch(_ changes: [String: Data?], replacing expected: [String: Data?], in folder: URL) throws {
    var previous: [String: Data?] = [:]

    for (name, body) in changes {
      let current = try readData(name, in: folder)
      guard current == expected[name] ?? nil || current == body else { throw ToolFailure("\(name) changed on disk.") }

      if current != body { previous[name] = current }
    }

    var written: [String] = []

    do {
      for name in previous.keys.sorted() {
        try replaceData(name, changes[name] ?? nil, in: folder)
        written.append(name)
      }
    } catch {
      var stranded: [String] = []

      for name in written {
        do {
          try replaceData(name, previous[name] ?? nil, in: folder)
        } catch let rollback {
          stranded.append("\(name) (\(rollback.localizedDescription))")
        }
      }

      guard stranded.isEmpty else { throw ToolFailure("\(error.localizedDescription) \(stranded.formatted(.list(type: .and))) could not be put back.") }

      throw error
    }
  }

  private static func replaceData(_ name: String, _ body: Data?, in folder: URL) throws {
    if let body { return try writeData(name, body, in: folder) }

    guard let file = dataFile(name, in: folder) else { throw ToolFailure("\(name) is not a data file name.") }
    if let record = record(name), try !isDirectory(folder.appending(path: record.collection).path) { return }

    do {
      try FileManager.default.removeItem(at: file)
    } catch CocoaError.fileNoSuchFile {}
  }

  /// Writes a data file after checking its name and contents. A record's collection folder is made when it is missing.
  public static func writeData(_ name: String, _ body: Data, in folder: URL) throws {
    guard let file = dataFile(name, in: folder) else { throw ToolFailure("\(name) is not a data file name.") }

    try checkContents(body, of: name)

    // A link in a collection's place would send the write outside the folder.
    if let record = record(name), try !isDirectory(folder.appending(path: record.collection).path) {
      try FileManager.default.createDirectory(at: folder.appending(path: record.collection, directoryHint: .isDirectory), withIntermediateDirectories: false)
    }

    try body.write(to: file, options: .atomic)
  }

  private static func data(method: String, name: String, body: Data, folder: URL) -> ArtifactReply {
    if name == "events" { return method == "GET" ? .events : .status(405) }

    guard let file = dataFile(name, in: folder) else { return .status(404) }

    switch method {
    case "GET":
      do {
        guard let data = try readData(name, in: folder) else { return .status(404) }

        return .response(status: 200, type: name.hasSuffix(".md") ? "text/markdown; charset=utf-8" : "application/json", body: data)
      } catch {
        log.error("Artifact data not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return .status(404)
      }
    case "PUT":
      do {
        try checkContents(body, of: name)
      } catch {
        return .status(400)
      }

      do {
        _ = try readData(name, in: folder)
      } catch {
        log.error("Artifact data not replaced at \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return .status(403)
      }

      do {
        try writeData(name, body, in: folder)
      } catch {
        log.error("Artifact data not written to \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return .status(500)
      }

      return .status(204)
    default:
      return .status(405)
    }
  }
}
