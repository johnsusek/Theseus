import AppKit
import ClaudeEngine

/// A project window's read-only facts about its folder: where it is, its git branch, remote and last commit, the instruction files
/// Claude reads and the MCP servers `.mcp.json` declares. Read again each time the list is shown.
final class ProjectInfoSidebar: NSViewController {
  private let project: URL
  private let stack = NSStackView()

  init(project: URL) {
    self.project = project
    super.init(nibName: nil, bundle: nil)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("ProjectInfoSidebar is built in code") }

  override func loadView() {
    stack.orientation = .vertical
    stack.alignment = .leading
    stack.spacing = 12
    stack.edgeInsets = NSEdgeInsets(top: 4, left: 16, bottom: 16, right: 16)
    stack.translatesAutoresizingMaskIntoConstraints = false
    let document = FlippedView()
    document.translatesAutoresizingMaskIntoConstraints = false
    document.addSubview(stack)
    let scroll = NSScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.autohidesScrollers = true
    scroll.documentView = document
    NSLayoutConstraint.activate([
      document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
      stack.topAnchor.constraint(equalTo: document.topAnchor),
      stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
      stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
      stack.bottomAnchor.constraint(equalTo: document.bottomAnchor)
    ])
    view = scroll
  }

  /// Reads the folder and git again and lists what it found.
  func refresh() {
    Task { [project] in
      let facts = await ProjectFacts.read(project)
      show(facts)
    }
  }

  private func show(_ facts: ProjectFacts) {
    for view in stack.arrangedSubviews { view.removeFromSuperview() }

    let none = String(localized: .projectInfoNone)
    add(String(localized: .projectInfoName), project.lastPathComponent)
    add(String(localized: .projectInfoLocation), (project.path as NSString).abbreviatingWithTildeInPath)
    add(String(localized: .projectInfoBranch), facts.branch ?? String(localized: .projectInfoNotRepository))

    if facts.branch != nil {
      add(String(localized: .projectInfoRemote), facts.remote ?? none)
      add(String(localized: .projectInfoLastCommit), facts.lastCommit ?? none)
    }

    add(String(localized: .projectInfoInstructions), facts.instructions.isEmpty ? none : facts.instructions.joined(separator: "\n"))
    add(String(localized: .projectInfoMcpServers), facts.mcpServers.isEmpty ? none : facts.mcpServers.joined(separator: "\n"))
  }

  private func add(_ label: String, _ value: String) {
    let title = NSTextField(labelWithString: label)
    title.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
    title.textColor = .secondaryLabelColor
    let detail = NSTextField(wrappingLabelWithString: value)
    detail.isSelectable = true
    detail.lineBreakMode = .byCharWrapping
    let pair = NSStackView(views: [title, detail])
    pair.orientation = .vertical
    pair.alignment = .leading
    pair.spacing = 2
    stack.addArrangedSubview(pair)
    pair.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32).isActive = true
    detail.widthAnchor.constraint(equalTo: pair.widthAnchor).isActive = true
  }
}

/// What the Info list shows, read off the main thread.
private struct ProjectFacts {
  var branch: String?
  var remote: String?
  var lastCommit: String?
  var instructions: [String] = []
  var mcpServers: [String] = []

  static func read(_ project: URL) async -> ProjectFacts {
    let git = URL(filePath: "/usr/bin/git")
    var facts = ProjectFacts()
    facts.branch = try? await runCommand(git, ["rev-parse", "--abbrev-ref", "HEAD"], in: project).trimmed
    facts.remote = try? await runCommand(git, ["remote", "get-url", "origin"], in: project).trimmed
    facts.lastCommit = try? await runCommand(git, ["log", "-1", "--format=%s (%cr)"], in: project).trimmed
    let files = ["CLAUDE.md", "CLAUDE.local.md", "AGENTS.md", ".claude/CLAUDE.md"]
    facts.instructions = files.filter { FileManager.default.fileExists(atPath: project.appending(path: $0).path) }

    if let data = try? Data(contentsOf: project.appending(path: ".mcp.json")), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let servers = json["mcpServers"] as? [String: Any] {
      facts.mcpServers = servers.keys.sorted()
    }

    return facts
  }
}

private extension String {
  /// Nil for empty output, so a missing remote or an empty repository shows as none.
  var trimmed: String? {
    let line = trimmingCharacters(in: .whitespacesAndNewlines)
    return line.isEmpty ? nil : line
  }
}

private final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}
