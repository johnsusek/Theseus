import Foundation

/// The file reads Doctor's checks share. Each is a quick look at one file or folder.
extension DoctorChecks {
  enum Parsed {
    case missing
    case object([String: Any])
    case failed(DoctorProblem.Reason, text: String?)
  }

  /// A JSON file: missing, its object, or why the CLI can't read it. `lenient` takes comments and trailing commas, as launch.json is read.
  /// A file this app may not open, such as one in a folder privacy settings guard, counts as missing, since the CLI may well read it.
  static func parse(_ file: URL, lenient: Bool = false) -> Parsed {
    let data: Data

    do {
      data = try Data(contentsOf: file)
    } catch CocoaError.fileReadNoSuchFile {
      return .missing
    } catch {
      log.error("Doctor could not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return .missing
    }

    let text = String(decoding: data, as: UTF8.self)

    do {
      guard let object = try JSONSerialization.jsonObject(with: data, options: lenient ? [.json5Allowed] : []) as? [String: Any] else { return .failed(.notObject, text: text) }

      if !lenient, let line = trailingCommaLine(in: text) { return .failed(.trailingComma(line: line), text: text) }

      return .object(object)
    } catch {
      return .failed(.text((error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String ?? error.localizedDescription), text: text)
    }
  }

  /// The line of the first comma followed by nothing but a `]` or `}`, outside strings.
  static func trailingCommaLine(in text: String) -> Int? {
    var line = 1
    var comma: Int?
    var inString = false
    var escaped = false

    for character in text {
      if character.isNewline { line += 1 }

      if inString {
        if escaped {
          escaped = false
        } else if character == "\\" {
          escaped = true
        } else if character == "\"" {
          inString = false
        }

        continue
      }

      switch character {
      case ",": comma = line
      case "]", "}": if let comma { return comma }
      case "\"":
        inString = true
        comma = nil
      default: if !character.isWhitespace { comma = nil }
      }
    }

    return nil
  }

  /// A text file's contents, nil when it is missing or unreadable.
  static func text(of file: URL) -> String? {
    do {
      return try String(contentsOf: file, encoding: .utf8)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      log.error("Doctor could not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  static func exists(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: file.path) }

  /// The visible folders in `folder`, following symlinks; a link with no target is left out.
  static func visibleFolders(in folder: URL) -> [URL] {
    names(in: folder).filter { !$0.hasPrefix(".") }.map { folder.appending(path: $0) }.filter { url in
      var isFolder: ObjCBool = false
      return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }
  }

  /// The `.md` files anywhere below `folder`, as paths relative to it, leaving out hidden ones.
  static func markdownFiles(under folder: URL) -> [String] {
    let paths: [String]

    do {
      paths = try FileManager.default.subpathsOfDirectory(atPath: folder.path)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Doctor could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }

    return paths.filter { path in path.hasSuffix(".md") && !path.split(separator: "/").contains { $0.hasPrefix(".") } }.sorted()
  }

  /// The symlinks in `folder`, and in its subfolders when `deep`, whose target is gone, each with the target it names.
  static func deadLinks(in folder: URL, deep: Bool) -> [(link: URL, target: String)] {
    var paths: [String]

    do {
      paths = deep ? try FileManager.default.subpathsOfDirectory(atPath: folder.path) : try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Doctor could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }

    paths.sort()

    return paths.compactMap { path in
      let link = folder.appending(path: path)

      do {
        guard try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType == .typeSymbolicLink, !exists(link) else { return nil }

        return (link, try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
      } catch {
        log.error("Doctor could not read the link \(link.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }

  static func names(in folder: URL) -> [String] {
    do {
      return try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Doctor could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  /// Whether `text` opens frontmatter with `---` and never closes it, which leaves the CLI no name or description to read.
  static func isUnclosed(_ text: String) -> Bool {
    let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    guard lines.first == "---" else { return false }

    return !lines.dropFirst().contains("---")
  }

  /// Whether `command` names something that runs: a path from `directory` or the home folder, or a name in a folder on `searchPath`.
  /// A command with a variable in it, or a bare name while the PATH is unknown, counts as found.
  static func finds(_ command: String, from directory: URL, home: URL, searchPath: String?) -> Bool {
    guard let name = command.split(separator: " ").first.map(String.init), !name.contains("$") else { return true }

    if name.hasPrefix("~/") { return FileManager.default.isExecutableFile(atPath: home.appending(path: String(name.dropFirst(2))).path) }

    if name.hasPrefix("/") { return FileManager.default.isExecutableFile(atPath: name) }

    if name.contains("/") { return FileManager.default.isExecutableFile(atPath: directory.appending(path: name).path) }

    guard let searchPath else { return true }

    return searchPath.split(separator: ":").contains { FileManager.default.isExecutableFile(atPath: URL(filePath: String($0)).appending(path: name).path) }
  }

  /// The files `name` runs as in the folders of `searchPath`, in its order. Links to one file, and a folder listed twice, count once.
  static func executables(named name: String, on searchPath: String) -> [URL] {
    var seen: Set<String> = []
    return searchPath.split(separator: ":").map { URL(filePath: String($0)).appending(path: name) }.filter { file in
      // A folder passes isExecutableFile, but the shell skips it.
      var isFolder: ObjCBool = false
      guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isFolder), !isFolder.boolValue else { return false }

      return FileManager.default.isExecutableFile(atPath: file.path) && seen.insert(file.resolvingSymlinksInPath().path).inserted
    }
  }

  /// A server or launch configuration as JSON, without `env` and `headers`, which can hold keys.
  static func describe(_ entry: [String: Any]) -> String? {
    do {
      let shown = entry.filter { !["env", "headers"].contains($0.key) }
      return String(decoding: try JSONSerialization.data(withJSONObject: shown, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    } catch {
      log.error("Doctor could not show a server entry: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// The `@path` imports in instructions `text` that name files, outside code: ones starting with `~/`, `/`, `./` or `../`, or ending in
  /// an extension. Mentions such as `@name` and packages such as `@types/node` are left out.
  static func imports(in text: String) -> [String] {
    var isFenced = false
    var found: [String] = []

    for line in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      let trimmed = line.trimmingCharacters(in: .whitespaces)

      if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
        isFenced.toggle()
        continue
      }

      guard !isFenced else { continue }

      let prose = String(line).replacing(/`[^`]*`/, with: "")

      for match in prose.matches(of: /(?:^|\s)@(\S+)/) {
        var path = String(match.output.1)

        while let last = path.last, ".,;:!?)]}\"'".contains(last) { path.removeLast() }

        let isPath = ["~/", "/", "./", "../"].contains { path.hasPrefix($0) }
        let pathExtension = URL(filePath: path).pathExtension

        if isPath || pathExtension.contains(where: \.isLetter) { found.append(path) }
      }
    }

    return found
  }

  /// The file an import names, from the folder of the file that imports it.
  static func resolve(_ path: String, from folder: URL, home: URL) -> URL {
    if path.hasPrefix("~/") { return home.appending(path: String(path.dropFirst(2))) }

    if path.hasPrefix("/") { return URL(filePath: path) }

    return folder.appending(path: path).standardizedFileURL
  }

  /// The files a memory index links to by relative path, without any `#` part.
  static func memoryLinks(in text: String) -> [String] {
    text.matches(of: /\[[^\]]*\]\(([^)\s]+)\)/).compactMap { match in
      let target = String(match.output.1)
      guard !target.contains(":"), !target.hasPrefix("#") else { return nil }

      let file = target.split(separator: "#", maxSplits: 1).first.map(String.init) ?? target
      return file.removingPercentEncoding ?? file
    }
  }

  static func modified(_ file: URL) -> Date? {
    do {
      return try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    } catch {
      log.error("Doctor could not read the date of \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }
}
