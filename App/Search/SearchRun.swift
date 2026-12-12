import AppKit
import Observation
import TheseusCore

/// A project window's search: the toolbar field's text, the Search list's scope and the results. The popover and the Search list both
/// read it, so a query runs once whichever of them shows.
@MainActor @Observable
final class SearchRun {
  enum Scope: Int {
    case project, all
  }

  private static let scopeKey = "SearchScope"
  /// Every result of the last query that finished, the window's project first.
  struct Found: Equatable {
    var typed = ""
    var groups: [SearchGroup] = []
  }

  private(set) var typed = ""
  private(set) var words: [String] = []
  private(set) var found = Found()
  /// Whether a query is still running, so the popover can show a spinner before its first results.
  private(set) var isSearching = false
  var scope = Scope(rawValue: UserDefaults.standard.integer(forKey: SearchRun.scopeKey)) ?? .project {
    didSet { UserDefaults.standard.set(scope.rawValue, forKey: Self.scopeKey) }
  }
  @ObservationIgnored private unowned let host: ProjectWindowController
  @ObservationIgnored private var searching: Task<Void, Never>?

  init(host: ProjectWindowController) { self.host = host }

  var project: String { host.project.path }
  var progress: SearchProgress { host.app.search.progress }

  /// Runs `typed` a moment after the last keystroke: Spotlight for transcripts, artifacts and triggers, and a walk of each open window's
  /// files for names.
  func search(_ typed: String) {
    guard typed != self.typed else { return }

    self.typed = typed
    searching?.cancel()
    words = SearchResults.words(typed)

    guard !words.isEmpty else {
      isSearching = false
      found = Found()
      return
    }

    isSearching = true

    let project = project
    var roots = Set<URL>()
    let walks = host.app.windows.flatMap { window in window.projects.all.compactMap { held in held.files.map { (root: $0.root, project: held.project) } } }.filter { roots.insert($0.root).inserted }

    searching = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(150))
      guard !Task.isCancelled else { return }

      var hits: [SearchHit] = []

      do {
        hits = try await SearchSpotlight.hits(typed)
      } catch is CancellationError {
        return
      } catch {
        log.error("Search failed: \(error.localizedDescription, privacy: .public)")
      }

      let skipped = FileSidebar.skippedNames

      for walk in walks {
        let ignored = await gitIgnoredPaths(root: walk.root)
        let found = await Task.detached(priority: .userInitiated) { SearchResults.files(typed, root: walk.root, skipped: skipped, ignored: ignored) }.value
        hits += found.map { SearchHit(target: .file(path: $0.path), project: walk.project.path, title: $0.lastPathComponent, date: nil) }
      }

      guard !Task.isCancelled, let self else { return }

      isSearching = false
      found = Found(typed: typed, groups: SearchResults.groups(hits, project: project))
    }
  }

  /// Opens a result, with the typed words in the Find bar as a phrase when the turn holds them as one, else only the first word.
  func open(_ target: SearchTarget) {
    let phrase = words.joined(separator: " ")
    let first = words.first

    Task {
      var query = first

      if words.count > 1, case .turn = target, let text = try? await SearchSpotlight.texts(of: [target])[target], text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) != nil { query = phrase }

      host.app.search.open(target, query: query, from: host)
    }
  }

  /// The right-edge text of a result: a file's path in its project or the date, after the project's name when it is another project.
  func detail(of group: SearchGroup) -> String {
    let other = group.project == project ? nil : projectName(group.project)
    var detail = group.date?.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))

    if case .file(let path) = group.target { detail = String(path.dropFirst(group.project.count + 1)) }

    return [other, detail].compactMap { $0 }.joined(separator: " \u{B7} ")
  }

  func projectName(_ path: String) -> String { projectTitle(URL(filePath: path), scratch: host.app.workspace.scratchDirectory) }

  /// `text` with the typed words in bold.
  func emphasized(_ text: String, size: CGFloat, color: NSColor = .labelColor) -> NSAttributedString {
    let shown = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color])

    for match in SearchResults.matches(of: words, in: text) { shown.addAttributes([.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.labelColor], range: NSRange(match, in: text)) }

    return shown
  }

  /// A result's kind icon: the file's own icon for a file.
  static func icon(of target: SearchTarget) -> NSImage? {
    switch target {
    case .turn: NSImage(systemSymbolName: "bubble.left", accessibilityDescription: nil)
    case .conversation: NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: nil)
    case .file(let path): NSWorkspace.shared.icon(forFile: path)
    case .artifact: NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
    case .trigger: NSImage(systemSymbolName: "bolt", accessibilityDescription: nil)
    }
  }
}
