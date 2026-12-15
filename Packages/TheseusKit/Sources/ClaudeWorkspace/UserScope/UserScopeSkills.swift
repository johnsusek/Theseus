import Foundation

extension UserScope {
  /// `config/skills/<name>/SKILL.md`, skipping hidden folders and `synced`. A folder may be a symlink; one with no `SKILL.md` is left out.
  static func personalSkills(in config: URL, usage: Usage) -> [Skill] {
    visibleFolders(in: config.appending(path: "skills")).filter { $0.lastPathComponent != "synced" }.compactMap { folder in
      skill(at: folder.appending(path: "SKILL.md"), name: folder.lastPathComponent, plugin: nil, usage: usage)
    }
  }

  /// The skills each claude.ai account's manifest lists, each in a folder named for it beside the manifest.
  static func claudeAISkills(in config: URL, usage: Usage) -> [Skill] {
    visibleFolders(in: config.appending(path: "skills/synced")).flatMap { account in
      let entries = jsonObject(at: account.appending(path: "manifest.json"))["skills"] as? [[String: Any]] ?? []

      return entries.compactMap { entry -> Skill? in
        guard let name = entry["name"] as? String else { return nil }

        let file = account.appending(path: "\(name)/SKILL.md")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }

        let used = usage.skills["anthropic-skills:\(name)"] ?? usage.skills[name]
        return Skill(name: name, summary: entry["description"] as? String ?? "", source: .claudeAI, file: file, isCommand: false, uses: used?.count ?? 0, lastUsed: used?.last, modified: fileFacts(file).modified)
      }
    }
  }

  /// The `.md` files under `folder`, named by their path with folders joined by `:`, and a plugin's prefixed with its name.
  static func commands(in folder: URL, plugin: String?, usage: Usage) -> [Skill] {
    markdownFiles(under: folder).compactMap { path in
      let file = folder.appending(path: path)
      guard let text = text(of: file) else { return nil }

      let local = String(path.dropLast(3)).replacingOccurrences(of: "/", with: ":")
      let name = plugin.map { "\($0):\(local)" } ?? local
      let used = usage.skills[name]
      return Skill(name: name, summary: frontmatter(of: text)["description"] ?? "", source: plugin.map(Source.plugin) ?? .personal, file: file, isCommand: true, uses: used?.count ?? 0, lastUsed: used?.last, modified: fileFacts(file).modified)
    }
  }

  /// A plugin's `skills/<name>/SKILL.md` files.
  static func pluginSkills(in folder: URL, plugin: String, usage: Usage) -> [Skill] {
    visibleFolders(in: folder).compactMap { skill(at: $0.appending(path: "SKILL.md"), name: $0.lastPathComponent, plugin: plugin, usage: usage) }
  }

  /// The visible folders in `folder`, following symlinks; a link with no target is left out.
  static func visibleFolders(in folder: URL) -> [URL] {
    let names: [String]

    do {
      names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }

    return names.filter { !$0.hasPrefix(".") }.sorted().map { folder.appending(path: $0) }.filter { url in
      var isFolder: ObjCBool = false
      return FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) && isFolder.boolValue
    }
  }

  private static func skill(at file: URL, name folderName: String, plugin: String?, usage: Usage) -> Skill? {
    guard let text = text(of: file) else { return nil }

    let fields = frontmatter(of: text)
    let local = fields["name"].flatMap { $0.isEmpty ? nil : $0 } ?? folderName
    let name = plugin.map { "\($0):\(local)" } ?? local
    let used = usage.skills[name]
    return Skill(name: name, summary: fields["description"] ?? "", source: plugin.map(Source.plugin) ?? .personal, file: file, isCommand: false, uses: used?.count ?? 0, lastUsed: used?.last, modified: fileFacts(file).modified)
  }
}
