import Foundation

/// One run's log: a header naming the command, then the command's output, then why its start failed when it did.
public struct ServerLog: Sendable {
  /// Every run's log, each named for the pid of the Theseus that wrote it.
  static let folder = FileManager.default.temporaryDirectory.appending(path: "Theseus-previews")

  /// The log file.
  public let file: URL

  /// Points at an existing log file.
  public init(_ file: URL) { self.file = file }

  /// The log of this Theseus's `number`th start, in a folder made for it.
  init(number: Int) throws {
    try FileManager.default.createDirectory(at: Self.folder, withIntermediateDirectories: true)
    file = Self.folder.appending(path: "\(getpid())-\(number).log")
  }

  /// Starts the file over with the header, which ends in a blank line.
  func begin(_ commandLine: String, name: String, started: Date, in directory: URL) throws {
    let header = "\(commandLine)\n# \(name), started \(started.formatted(date: .numeric, time: .standard))\n# in \(directory.path)\n\n"

    try Data(header.utf8).write(to: file)
  }

  /// Adds why a start failed to the end, making the file when nothing ran to write it.
  func append(failure reason: String) {
    if !FileManager.default.fileExists(atPath: file.path) { FileManager.default.createFile(atPath: file.path, contents: nil) }

    do {
      let handle = try FileHandle(forWritingTo: file)
      _ = try handle.seekToEnd()
      try handle.write(contentsOf: Data("\n# \(reason)\n".utf8))
      try handle.close()
    } catch {
      log.error("Start failure not written to \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  /// The first local address the server printed, on the port it printed and the path of `url`.
  @concurrent
  func printedAddress(at url: URL) async -> URL? {
    let text: String

    do {
      text = try String(contentsOf: file, encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
      text = ""
    } catch {
      log.error("Server log not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      text = ""
    }

    // Past the header, whose command line could hold an address of its own.
    let output = text.range(of: "\n\n").map { text[$0.upperBound...] } ?? ""
    let plain = output.replacing(/\u{1B}\[[0-9;]*m/, with: "")
    guard let match = plain.firstMatch(of: /https?:\/\/(?:localhost|127\.0\.0\.1|\[::1\]):(\d+)/), let port = Int(match.1) else { return nil }

    var address = URLComponents(url: url, resolvingAgainstBaseURL: false)
    address?.port = port
    return address?.url
  }

  /// The end of the output, optionally only the lines that look like errors or that contain `search`.
  @concurrent
  public func tail(lines: Int, onlyErrors: Bool, search: String?) async -> String {
    let handle: FileHandle

    do {
      handle = try FileHandle(forReadingFrom: file)
    } catch CocoaError.fileNoSuchFile {
      return "(no output yet)"
    } catch {
      log.error("Server log not opened \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return "(no output yet)"
    }

    defer { do { try handle.close() } catch { log.error("Server log not closed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)") } }

    let limit = 512 * 1024
    let data: Data

    do {
      let end = try handle.seekToEnd()
      let start = end > limit ? end - UInt64(limit) : 0
      try handle.seek(toOffset: start)
      data = try handle.read(upToCount: Int(end - start)) ?? Data()
    } catch {
      return "(no output yet)"
    }

    let errorWords = ["error", "exception", "failed", "fatal"]
    let kept = String(decoding: data, as: UTF8.self).replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "").trimmingCharacters(in: .newlines).split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map(String.init).filter { line in
      (!onlyErrors || errorWords.contains { line.localizedCaseInsensitiveContains($0) }) && (search.map { line.localizedCaseInsensitiveContains($0) } ?? true)
    }

    return kept.isEmpty ? "(no matching output)" : kept.suffix(lines).joined(separator: "\n").trimmingCharacters(in: .newlines)
  }

  /// The output's last non-blank line, without color codes; nil when only the header is there.
  @concurrent
  func lastLine() async -> String? {
    let data: Data
    var start: UInt64 = 0

    do {
      let handle = try FileHandle(forReadingFrom: file)
      defer { do { try handle.close() } catch { log.error("Server log not closed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)") } }
      let end = try handle.seekToEnd()
      start = end > 4096 ? end - 4096 : 0
      try handle.seek(toOffset: start)
      data = try handle.read(upToCount: Int(end - start)) ?? Data()
    } catch CocoaError.fileNoSuchFile {
      return nil
    } catch {
      log.error("Server log not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }

    let text = String(decoding: data, as: UTF8.self)
    // From the file's start, skip the header, which ends in a blank line.
    let output = start > 0 ? Substring(text) : text.range(of: "\n\n").map { text[$0.upperBound...] } ?? ""
    let plain = output.replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")
    return plain.split(whereSeparator: \.isNewline).last { !$0.allSatisfy(\.isWhitespace) }.map { $0.trimmingCharacters(in: .whitespaces) }
  }

  /// Deletes the logs of every Theseus that no longer runs.
  static func removeLeftovers(in folder: URL = ServerLog.folder) {
    let files: [URL]

    do {
      files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
      files = []
    } catch {
      log.error("Could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      files = []
    }

    for file in files {
      guard let pid = file.lastPathComponent.split(separator: "-").first.flatMap({ pid_t($0) }), kill(pid, 0) != 0, errno == ESRCH else { continue }

      do {
        try FileManager.default.removeItem(at: file)
      } catch {
        log.error("Server log not removed \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }
  }
}
