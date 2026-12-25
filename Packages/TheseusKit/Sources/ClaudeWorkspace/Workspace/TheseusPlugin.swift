import ClaudeEngine
import Foundation

/// The Claude Code plugin every session Theseus starts loads: the skills for Mac apps and for applets.
public enum TheseusPlugin {
  /// The plugin's folder in this package's resources.
  static let folder = Bundle.module.url(forResource: "theseus", withExtension: nil)

  /// The applet-design skill without its frontmatter, for the confined applet sessions, which have no Skill tool to load it.
  public static let appletDesign: String = {
    guard let file = folder?.appending(path: "skills/applet-design/SKILL.md") else {
      log.error("The theseus plugin is missing from \(Bundle.module.bundlePath, privacy: .public)")
      return "Theseus's Mac conventions for applets are missing from its bundle. Tell the user so before anything else."
    }

    do {
      let text = try String(contentsOf: file, encoding: .utf8)
      guard text.hasPrefix("---\n"), let end = text.range(of: "\n---\n") else { return text }

      return String(text[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    } catch {
      log.error("Could not read the applet-design skill: \(error.localizedDescription, privacy: .public)")
      return "Theseus's Mac conventions for applets did not read (\(error.localizedDescription)). Tell the user so before anything else."
    }
  }()

  /// Loads the plugin into a launch, letting the session read the plugin's files, such as the sketch template, without asking.
  static func add(to options: inout SessionOptions) {
    guard let folder else {
      log.error("The theseus plugin is missing from \(Bundle.module.bundlePath, privacy: .public)")
      return
    }

    options.extraArguments += ["--plugin-dir", folder.path]
    options.allowedTools.append("Read(/\(folder.path)/**)")
  }
}
