import Foundation

extension UserScope {
  /// One line of Doctor's checklist and the items that make it fail.
  public struct Check: Sendable, Equatable, Identifiable {
    public let id: ID
    public var status: Status
    /// Why the whole check could not run, such as Offline or the probe's error.
    public var reason: Reason?
    public var items: [Item]

    public init(_ id: ID, status: Status, reason: Reason? = nil, items: [Item] = []) {
      self.id = id
      self.status = status
      self.reason = reason
      self.items = items
    }

    /// Fails with `items`, or passes without any. In Use is advice, so it warns instead of failing.
    init(_ id: ID, items: [Item]) {
      self.init(id, status: items.isEmpty ? .passed : id == .inUse ? .warning : .failed, items: items)
    }

    /// Doctor's checks in the order it lists them.
    public enum ID: String, Sendable, CaseIterable {
      case claudeStarts, signedIn, installationCheck, cliUpToDate, settingsFiles
      case skillsComplete, skillLinks, uniqueNames, uniqueContent, copies, skillsUpToDate, inUse
      case pluginsInstalled, pluginsUpToDate, synced
      case serverCommands, connected, authenticated

      public var group: Group {
        switch self {
        case .claudeStarts, .signedIn, .installationCheck, .cliUpToDate, .settingsFiles: .installation
        case .skillsComplete, .skillLinks, .uniqueNames, .uniqueContent, .copies, .skillsUpToDate, .inUse: .skills
        case .pluginsInstalled, .pluginsUpToDate, .synced: .plugins
        case .serverCommands, .connected, .authenticated: .servers
        }
      }
    }

    public enum Group: String, Sendable, CaseIterable { case installation, skills, plugins, servers }

    public enum Status: Sendable, Equatable { case running, passed, warning, failed }
  }

  /// Why an item fails. `text` holds a path, a name or what the CLI said, shown as it is.
  public enum Reason: Sendable, Equatable {
    case text(String), source(Source), date(Date), newest(String)
    case same, differs, offline, notUsed, noSkillFile, noDescription, notInstalled, missing, unreadable
  }

  /// A failing item: a file, skill, plugin or server, and where its row is.
  public struct Item: Sendable, Equatable {
    public let name: String
    public let reason: Reason?
    /// What the detail shows when the item is selected; nil for `.claude.json` and anything with no file.
    public let file: URL?
    /// The row the item's jump selects, by its table and id.
    public let kind: Kind?
    public let row: String?

    public init(_ name: String, reason: Reason?, file: URL? = nil, kind: Kind? = nil, row: String? = nil) {
      self.name = name
      self.reason = reason
      self.file = file
      self.kind = kind
      self.row = row
    }
  }

  // MARK: Disk checks

  static func diskChecks(_ scope: UserScope, config: URL, state: URL, settings: [String: Any], agents: URL, now: Date) -> [Check] {
    let skillsFolder = config.appending(path: "skills")
    let personalFolders = visibleFolders(in: skillsFolder).filter { $0.lastPathComponent != "synced" }
    let manifests = ["skills/synced", "plugins/synced"].flatMap { visibleFolders(in: config.appending(path: $0)).map { $0.appending(path: "manifest.json") } }
    let skills = scope.skills.filter { $0.source != .builtIn }

    // Settings Files
    let settingsFiles = [config.appending(path: "settings.json"), state, config.appending(path: "plugins/installed_plugins.json")] + manifests
    let unparsed = settingsFiles.compactMap { file in
      parseFailure(of: file).map { Item(relativePath(file, in: config), reason: $0, file: file == state ? nil : file) }
    }

    // Complete
    var incomplete = personalFolders.filter { !FileManager.default.fileExists(atPath: $0.appending(path: "SKILL.md").path) }.map { Item($0.lastPathComponent, reason: .noSkillFile) }
    // A description over several lines reads as empty, so only a file with no description key at all fails.
    let undescribed = { (summary: String, file: URL?) in summary.isEmpty && (file.flatMap(text(of:)).map { frontmatter(of: $0)["description"] == nil } ?? true) }
    incomplete += skills.filter { undescribed($0.summary, $0.source == .claudeAI ? nil : $0.file) }.map { Item($0.name, reason: .noDescription, file: $0.file, kind: .skills, row: $0.id) }
    incomplete += scope.subagents.filter { $0.source != .builtIn && undescribed($0.summary, $0.file) }.map { Item($0.name, reason: .noDescription, file: $0.file, kind: .subagents, row: $0.id) }

    // Links
    let links = deadLinks(in: skillsFolder, deep: false) + deadLinks(in: config.appending(path: "commands"), deep: true) + deadLinks(in: config.appending(path: "agents"), deep: true)
    let dead = links.map { link, target in Item(relativePath(link, in: config), reason: .text(target)) }

    // Unique Names
    let named = Dictionary(grouping: skills, by: \.name).filter { $0.value.count > 1 }
    let duplicates = skills.filter { named[$0.name] != nil }.map { Item($0.name, reason: .source($0.source), file: $0.file, kind: .skills, row: $0.id) }

    // Unique Content
    let texts = skills.filter { !$0.isCommand }.compactMap { skill in skill.file.flatMap(text(of:)).map { (skill, $0) } }
    let sameText = Dictionary(grouping: texts, by: \.1).values.filter { Set($0.map(\.0.name)).count > 1 }
    let twins = sameText.flatMap { group in
      group.map { skill, _ in Item(skill.name, reason: .text(group.map(\.0.name).filter { $0 != skill.name }.joined(separator: ", ")), file: skill.file, kind: .skills, row: skill.id) }
    }

    // Copies
    let copies = personalFolders.compactMap { folder -> Item? in
      let other = agents.appending(path: "skills/\(folder.lastPathComponent)")
      guard !isLink(folder), FileManager.default.fileExists(atPath: other.path) else { return nil }

      let file = folder.appending(path: "SKILL.md")
      return Item(folder.lastPathComponent, reason: sameContents(folder, other) ? .same : .differs, file: file, kind: .skills, row: file.path)
    }

    // In Use
    let stale = now.addingTimeInterval(-90 * 86400)
    let unused = skills.filter { skill in
      guard !skill.isCommand else { return false }

      switch skill.source {
      case .personal, .plugin: return (skill.lastUsed ?? .distantPast) < stale
      default: return false
      }
    }.map { Item($0.name, reason: $0.lastUsed.map(Reason.date) ?? .notUsed, file: $0.file, kind: .skills, row: $0.id) }

    // Installed
    let enabled = (settings["enabledPlugins"] as? [String: Any] ?? [:]).filter { $0.value as? Bool == true }.keys.sorted()
    let known = Set(scope.plugins.map(\.id))
    var uninstalled = enabled.filter { !known.contains($0) }.map { Item($0, reason: .notInstalled) }
    uninstalled += scope.plugins.filter { plugin in plugin.isEnabled && !(plugin.folder.map { FileManager.default.fileExists(atPath: $0.path) } ?? false) }.map { Item($0.id, reason: .missing, kind: .plugins, row: $0.id) }

    // Synced
    let unsynced = manifests.compactMap { manifest -> Item? in
      guard let updated = jsonObject(at: manifest)["lastUpdated"] as? Double else { return nil }

      let date = Date(timeIntervalSince1970: updated / 1000)
      return date < now.addingTimeInterval(-7 * 86400) ? Item(relativePath(manifest, in: config), reason: .date(date), file: manifest) : nil
    }

    // Commands
    let missing = scope.servers.filter { $0.kind == .stdio && $0.command.hasPrefix("/") && !FileManager.default.fileExists(atPath: $0.command) }.map { Item($0.name, reason: .text($0.command), kind: .servers, row: $0.id) }

    return [
      Check(.settingsFiles, items: unparsed), Check(.skillsComplete, items: incomplete), Check(.skillLinks, items: dead), Check(.uniqueNames, items: duplicates),
      Check(.uniqueContent, items: twins), Check(.copies, items: copies), Check(.inUse, items: unused), Check(.pluginsInstalled, items: uninstalled),
      Check(.synced, items: unsynced), Check(.serverCommands, items: missing)
    ]
  }

  /// Why a JSON file that exists cannot be used; nil when it parses or is missing.
  private static func parseFailure(of file: URL) -> Reason? {
    do {
      let data = try Data(contentsOf: file)
      return try JSONSerialization.jsonObject(with: data) is [String: Any] ? nil : .unreadable
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      return .text(error.localizedDescription)
    }
  }

  /// The symlinks in `folder`, and below it when `deep`, whose target is gone, with the target each names.
  private static func deadLinks(in folder: URL, deep: Bool) -> [(URL, String)] {
    let paths: [String]

    do {
      paths = deep ? try FileManager.default.subpathsOfDirectory(atPath: folder.path) : try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }

    return paths.sorted().compactMap { path in
      let link = folder.appending(path: path)
      guard isLink(link), !FileManager.default.fileExists(atPath: link.path) else { return nil }

      do {
        return (link, try FileManager.default.destinationOfSymbolicLink(atPath: link.path))
      } catch {
        log.error("Could not read the link \(link.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return (link, "")
      }
    }
  }

  private static func isLink(_ url: URL) -> Bool {
    do {
      return try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType == .typeSymbolicLink
    } catch {
      return false
    }
  }

  /// Whether two folders hold the same files with the same bytes, ignoring hidden ones.
  private static func sameContents(_ first: URL, _ second: URL) -> Bool {
    func files(_ folder: URL) -> [String: Data] {
      let root = folder.resolvingSymlinksInPath()
      guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles) else { return [:] }

      var files: [String: Data] = [:]

      for case let file as URL in walk {
        do {
          guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }

          files[relativePath(file, in: root)] = try Data(contentsOf: file)
        } catch {
          log.error("Could not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
      }

      return files
    }

    return files(first) == files(second)
  }

  /// `file`'s path below `config`, or its whole path with `~` when it is elsewhere.
  static func relativePath(_ file: URL, in config: URL) -> String {
    let base = config.standardizedFileURL.path + "/"
    let path = file.standardizedFileURL.path
    return path.hasPrefix(base) ? String(path.dropFirst(base.count)) : (path as NSString).abbreviatingWithTildeInPath
  }

  // MARK: Probe checks

  /// Claude Starts, Signed In, Connected and Authenticated from what the probe has answered so far, and `servers` with their status.
  static func probeChecks(_ probe: Probe, servers: [Server]) -> [Check] {
    var starts = Check(.claudeStarts, status: .running)
    var signedIn = Check(.signedIn, status: .running)
    var connected = Check(.connected, status: .running)
    var authenticated = Check(.authenticated, status: .running)

    if let info = probe.initialize {
      let account = info.account
      starts.status = .passed
      // A signed-out CLI answers with a token source of "none". A Bedrock or Vertex account has no email, only its provider.
      let hasCredential = [account.email, account.tokenSource, account.apiKeySource].contains { $0 != nil && $0 != "none" }
      let isThirdParty = account.apiProvider != nil && account.apiProvider != "firstParty"
      signedIn.status = hasCredential || isThirdParty ? .passed : .failed
    } else if let failure = probe.failure {
      starts = Check(.claudeStarts, status: .failed, reason: .text(failure))
      signedIn.status = .warning
    }

    let settled = probe.isFinished || (probe.servers != nil && !servers.contains { $0.status == "pending" })

    if probe.servers != nil, settled {
      connected = Check(.connected, items: servers.filter { $0.status == "failed" }.map { Item($0.name, reason: $0.error.map(Reason.text), kind: .servers, row: $0.id) })
      authenticated = Check(.authenticated, items: servers.filter { $0.status == "needs-auth" }.map { Item($0.name, reason: nil, kind: .servers, row: $0.id) })
    } else if probe.failure != nil || probe.isFinished {
      connected.status = .warning
      authenticated.status = .warning
    }

    return [starts, signedIn, connected, authenticated]
  }

  // MARK: Installation Check

  /// `claude doctor`'s verdict: the issues it lists, each with its fix, then each of its `Key: value` lines whether it passes or not.
  public static func installationCheck(output: String, succeeded: Bool) -> Check {
    let lines = output.split(whereSeparator: \.isNewline).map(String.init)
    var issues: [Item] = []
    var facts: [Item] = []

    for (index, line) in lines.enumerated() {
      // An issue is a "- " line, with its fix indented on the line below.
      if line.hasPrefix("- ") {
        let below = index + 1 < lines.count ? lines[index + 1].trimmingCharacters(in: .whitespaces) : ""
        issues.append(Item(String(line.dropFirst(2)), reason: below.hasPrefix("Fix: ") ? .text(String(below.dropFirst(5))) : nil))
        continue
      }

      guard let first = line.first, first.isLetter, first.isUppercase, let colon = line.range(of: ": ") else { continue }

      let key = line[..<colon.lowerBound]
      guard key.count <= 40 else { continue }

      facts.append(Item(String(key), reason: .text(String(line[colon.upperBound...]).trimmingCharacters(in: .whitespaces))))
    }

    return Check(.installationCheck, status: succeeded && output.contains("No installation issues found") ? .passed : .failed, items: issues + facts)
  }
}
