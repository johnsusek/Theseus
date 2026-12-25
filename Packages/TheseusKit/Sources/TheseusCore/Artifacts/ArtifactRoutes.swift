import Darwin
import Foundation
import UniformTypeIdentifiers

/// What the app does with a request: answer it, or keep it open as a change-event stream.
public enum ArtifactReply: Equatable, Sendable {
  /// A whole response with its status, MIME type and body.
  case response(status: Int, type: String, body: Data)
  /// A file in the folder to stream, with its MIME type and size; the handle is nil for a `HEAD` request.
  case asset(type: String, size: Int64, handle: FileHandle?)
  /// A request for the change-event stream of the folder's data files.
  case events

  private static let reasons = [200: "OK", 204: "No Content", 400: "Bad Request", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed", 500: "Internal Server Error"]

  /// A plain-text response with the status code's reason as its body, empty for 204.
  public static func status(_ code: Int) -> ArtifactReply { .response(status: code, type: "text/plain; charset=utf-8", body: code == 204 ? Data() : Data((reasons[code] ?? "").utf8)) }
}

/// Routes requests for one artifact folder: its files, and the data bridge under `/_data/`.
///
/// - `GET /_data/<name>.json` reads a JSON file in the folder's `data` subfolder, `PUT` replaces it with a valid JSON body. A
///   `<name>.md` markdown file works the same with a UTF-8 body, and so does a record, `<collection>/<id>.json`.
/// - `GET /_data/events` streams a `change` event whenever a file in `data` changes.
public enum ArtifactRoutes {
  /// The subfolder of an artifact's folder that holds its data files, the only place an artifact reads or writes them.
  public static let dataFolderName = "data"

  /// The `data` subfolder of `folder`.
  public static func dataFolder(of folder: URL) -> URL { folder.appending(path: dataFolderName, directoryHint: .isDirectory) }

  /// The largest data file an applet reads or writes, and all its data files together.
  public static let fileLimit = 1 << 20
  /// The most bytes an artifact's data files may hold together, 10 MB.
  public static let folderLimit = 10 << 20
  /// Why a data file is not held once the artifact's data files together pass `folderLimit`.
  public static let folderLimitFailure = "the artifact's data files pass 10 MB"

  /// Answers a request for `path` in `folder`: a data bridge call under `/_data/`, or a `GET` or `HEAD` of a file. Hidden files and
  /// paths that resolve outside the folder answer 404.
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

  /// The file in the `data` subfolder of `folder` that a data name names: `notes.json` or `notes.md` (letters, digits, `_` and `-`
  /// before `.json` or `.md`), or a record such as `items/0j3k8q2a7m.json` one folder down.
  public static func dataFile(_ name: String, in folder: URL) -> URL? {
    if record(name) != nil { return dataFolder(of: folder).appending(path: name) }

    let suffix = [".json", ".md"].first { name.hasSuffix($0) } ?? ""
    let stem = name.dropLast(suffix.count)
    guard ![Library.Item.artifactManifest, Library.Item.appletManifest].contains(where: { name.caseInsensitiveCompare($0) == .orderedSame }),
          !suffix.isEmpty, !stem.isEmpty, stem.allSatisfy({ $0.isLetter || $0.isNumber || "_-".contains($0) }) else { return nil }

    return dataFolder(of: folder).appending(path: name)
  }

  /// Throws unless `data` is missing or a real directory directly inside `folder`, never a symlink to one; with `creating`, makes it
  /// when it is missing. Returns whether it exists.
  @discardableResult
  public static func checkDataFolder(in folder: URL, creating: Bool = false) throws -> Bool {
    let path = dataFolder(of: folder).path
    var info = stat()

    guard lstat(path, &info) == 0 else {
      guard errno == ENOENT else { throw fileAccessError(errno) }
      guard creating else { return false }

      try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: false)
      return true
    }

    guard info.st_mode & S_IFMT == S_IFDIR else { throw ToolFailure("The artifact's \(dataFolderName) is not a folder.") }

    return true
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
    let data = dataFolder(of: folder)
    var target = stat()
    guard lstat(data.appending(path: name).path, &target) == 0 else { return [] }

    return Set(names.filter { other in
      var info = stat()
      guard other != name, other.caseInsensitiveCompare(name) == .orderedSame, lstat(data.appending(path: other).path, &info) == 0 else { return false }

      return info.st_dev == target.st_dev && info.st_ino == target.st_ino
    })
  }

  /// The data files of a folder as last read, with each read failure.
  public struct Snapshot: Equatable, Sendable {
    /// Each data file's bytes by data name.
    public var files: [String: Data] = [:]
    /// Why a data file or collection did not read, by its name.
    public var failures: [String: String] = [:]
    /// Why the `data` folder could not be listed, nil when it was.
    public var listingFailure: String?

    /// Makes an empty snapshot.
    public init() {}

    /// The snapshot with the named data files read again and the named collections listed again. Other names are left out, and a
    /// folder that could not be listed before is read whole.
    public func reading(_ names: Set<String>, in folder: URL) -> Snapshot {
      guard listingFailure == nil else { return ArtifactRoutes.dataFiles(in: folder, keeping: self) }

      let limits = ArtifactDataLimits.of(folder)
      var updated = self
      var held = files.reduce(0) { total, entry in total + entry.value.count }

      for name in names.sorted() {
        if ArtifactRoutes.dataFile(name, in: folder) != nil {
          ArtifactRoutes.read(name, in: folder, into: &updated, keeping: self, limits: limits, held: &held)
        } else if ArtifactRoutes.isCollection(name) {
          ArtifactRoutes.readCollection(name, in: folder, into: &updated, keeping: self, limits: limits, held: &held)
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

  /// Reads every data file and collection in the folder's `data` subfolder.
  ///
  /// Preserves the last readable bytes for files whose read fails. A successful listing can confirm removals. When the folder's limits
  /// cap its data and the files held pass that cap, the file that passed it and every later one, by name, are failures with nothing
  /// held.
  public static func dataFiles(in folder: URL, keeping previous: Snapshot = Snapshot()) -> Snapshot {
    let names: [String]

    do {
      names = try checkDataFolder(in: folder) ? try FileManager.default.contentsOfDirectory(atPath: dataFolder(of: folder).path) : []
    } catch {
      var snapshot = previous
      snapshot.listingFailure = error.localizedDescription
      return snapshot
    }

    let limits = ArtifactDataLimits.of(folder)
    var snapshot = Snapshot()
    var held = 0

    for name in names.sorted() {
      if dataFile(name, in: folder) != nil {
        read(name, in: folder, into: &snapshot, keeping: previous, limits: limits, held: &held)
      } else if isCollection(name) {
        readCollection(name, in: folder, into: &snapshot, keeping: previous, limits: limits, held: &held)
      }
    }

    return snapshot
  }

  /// Puts the data file's bytes in `snapshot`, or its read failure beside the bytes `previous` held.
  public static func read(_ name: String, in folder: URL, into snapshot: inout Snapshot, keeping previous: Snapshot) {
    var held = snapshot.files.reduce(0) { total, entry in total + entry.value.count }
    read(name, in: folder, into: &snapshot, keeping: previous, limits: .of(folder), held: &held)
  }

  /// Reads one data file into `snapshot`, keeping `held`, the bytes the snapshot holds, current. Once `held` passes the folder's cap
  /// the file is a failure with nothing held.
  private static func read(_ name: String, in folder: URL, into snapshot: inout Snapshot, keeping previous: Snapshot, limits: ArtifactDataLimits, held: inout Int) {
    held -= snapshot.files.removeValue(forKey: name)?.count ?? 0

    if let cap = limits.folder, held > cap {
      snapshot.failures[name] = folderLimitFailure
      return
    }

    do {
      let data = try readData(name, in: folder)
      held += data?.count ?? 0

      if let cap = limits.folder, held > cap {
        snapshot.failures[name] = folderLimitFailure
        return
      }

      snapshot.files[name] = data
      snapshot.failures[name] = nil
    } catch {
      snapshot.files[name] = previous.files[name]
      snapshot.failures[name] = error.localizedDescription
      held += previous.files[name]?.count ?? 0
    }
  }

  /// Replaces the collection's records in `snapshot` with those in its folder now, the first `limits.records` by id. A folder that
  /// cannot be listed keeps the records `previous` held, with the failure under the collection's name; a missing folder, or a name
  /// that is no folder, has none.
  private static func readCollection(_ collection: String, in folder: URL, into snapshot: inout Snapshot, keeping previous: Snapshot, limits: ArtifactDataLimits, held: inout Int) {
    let prefix = collection + "/"
    let directory = dataFolder(of: folder).appending(path: collection, directoryHint: .isDirectory)
    let names: [String]

    for (name, data) in snapshot.files where name.hasPrefix(prefix) {
      held -= data.count
      snapshot.files[name] = nil
    }

    snapshot.failures = snapshot.failures.filter { !$0.key.hasPrefix(prefix) && $0.key != collection }

    do {
      guard try isDirectory(directory.path) else { return }

      names = try FileManager.default.contentsOfDirectory(atPath: directory.path).map { prefix + $0 }.filter { record($0) != nil }.sorted()
    } catch CocoaError.fileReadNoSuchFile {
      return
    } catch {
      for (name, data) in previous.files where name.hasPrefix(prefix) {
        snapshot.files[name] = data
        held += data.count
      }

      snapshot.failures[collection] = error.localizedDescription
      return
    }

    if names.count > limits.records { snapshot.failures[collection] = "\(collection) holds more than \(limits.records.formatted()) records" }

    for name in names.prefix(limits.records) {
      read(name, in: folder, into: &snapshot, keeping: previous, limits: limits, held: &held)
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

  /// Reads a data file, nil when there is none. When `limited`, a file over the folder's limit for it is refused by its size before any
  /// read; the web artifact routes read any size.
  public static func readData(_ name: String, in folder: URL, limited: Bool = true) throws -> Data? {
    guard dataFile(name, in: folder) != nil else { throw ToolFailure("\(name) is not a data file name.") }

    let limit = ArtifactDataLimits.of(folder).limit(for: name)
    let tooLarge = ToolFailure("it is larger than \(limit.formatted(.byteCount(style: .memory)))")

    do {
      // The open follows no symlink after the folder itself, so neither `data`, a collection's folder nor the file can point elsewhere.
      let root = try canonicalPath(folder)
      let opened = try openRegularFile(dataFolder(of: URL(filePath: root, directoryHint: .isDirectory)).appending(path: name).path)
      guard !limited || opened.size <= limit else { throw tooLarge }

      // The file can grow between the size check and the read.
      let data = try (limited ? opened.handle.read(upToCount: limit + 1) : opened.handle.readToEnd()) ?? Data()
      guard !limited || data.count <= limit else { throw tooLarge }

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

  static func fileAccessError(_ error: Int32) -> any Error {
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
    guard try checkDataFolder(in: folder) else { return }
    if let record = record(name), try !isDirectory(dataFolder(of: folder).appending(path: record.collection).path) { return }

    do {
      try FileManager.default.removeItem(at: file)
    } catch CocoaError.fileNoSuchFile {}
  }

  /// Writes a data file after checking its name and contents, making `data` on the first write and a record's collection folder when
  /// it is missing.
  public static func writeData(_ name: String, _ body: Data, in folder: URL) throws {
    guard let file = dataFile(name, in: folder) else { throw ToolFailure("\(name) is not a data file name.") }

    try checkContents(body, of: name)
    try checkDataFolder(in: folder, creating: true)

    // A link in a collection's place would send the write outside the folder.
    if let record = record(name), try !isDirectory(dataFolder(of: folder).appending(path: record.collection).path) {
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: false)
    }

    try body.write(to: file, options: .atomic)
  }

  private static func data(method: String, name: String, body: Data, folder: URL) -> ArtifactReply {
    if name == "events" { return method == "GET" ? .events : .status(405) }

    guard let file = dataFile(name, in: folder) else { return .status(404) }

    switch method {
    case "GET":
      do {
        guard let data = try readData(name, in: folder, limited: false) else { return .status(404) }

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
        _ = try readData(name, in: folder, limited: false)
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
