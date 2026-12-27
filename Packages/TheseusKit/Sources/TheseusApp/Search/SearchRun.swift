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
  private var pickedScope = Scope(rawValue: UserDefaults.standard.integer(forKey: SearchRun.scopeKey)) ?? .project
  /// The window's project was made by name alone, so its search finds nothing outside it.
  let isProjectOnly: Bool
  var scope: Scope {
    get { isProjectOnly ? .project : pickedScope }
    set {
      guard !isProjectOnly else { return }

      pickedScope = newValue
      UserDefaults.standard.set(newValue.rawValue, forKey: Self.scopeKey)
    }
  }
  /// Held weakly: the sidebar's observations keep the run registered on the app's search progress after its window closes, which must not
  /// keep the window's navigator, panel and servers alive.
  @ObservationIgnored private weak var context: WindowContext?
  @ObservationIgnored private var searching: Task<Void, Never>?
  @ObservationIgnored private unowned let search: Search
  var project: String
  var progress: SearchProgress { search.progress }

  init(context: WindowContext) {
    self.context = context
    search = context.services.search
    project = context.project.path
    isProjectOnly = isFolderless(context.project)
  }

  /// Runs `typed` a moment after the last keystroke through Spotlight, for transcripts, library items and triggers.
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

    searching = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(150))
      } catch {
        return
      }

      guard !Task.isCancelled else { return }

      var hits: [SearchHit] = []

      do {
        hits = try await SearchSpotlight.hits(typed)
      } catch is CancellationError {
        return
      } catch {
        log.error("Search failed: \(error.localizedDescription, privacy: .public)")
      }

      guard !Task.isCancelled, let self else { return }

      isSearching = false
      found = Found(typed: typed, groups: SearchResults.groups(hits, project: project).filter { !self.isProjectOnly || $0.project == project })
    }
  }

  /// Opens a result, with the typed words in the Find bar as a phrase when the turn holds them as one, else only the first word.
  func open(_ target: SearchTarget) {
    let phrase = words.joined(separator: " ")
    let first = words.first

    Task {
      var query = first

      if words.count > 1, case .turn = target {
        do {
          if let text = try await SearchSpotlight.texts(of: [target])[target], text.range(of: phrase, options: [.caseInsensitive, .diacriticInsensitive]) != nil { query = phrase }
        } catch {
          log.error("Could not read the result's text for the Find bar: \(error.localizedDescription, privacy: .public)")
        }
      }

      search.open(target, query: query, from: context?.controller)
    }
  }

  /// The right-edge text of a result: the date, after the project's name when it is another project.
  func detail(of group: SearchGroup) -> String {
    let other = group.project == project ? nil : projectName(group.project)
    let detail = group.date?.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))

    return [other, detail].compactMap { $0 }.joined(separator: " \u{B7} ")
  }

  func projectName(_ path: String) -> String { URL(filePath: path).lastPathComponent }

  /// A result's kind icon.
  static func icon(of target: SearchTarget) -> NSImage? {
    switch target {
    case .turn: NSImage(systemSymbolName: "bubble.left", accessibilityDescription: nil)
    case .conversation: NSImage(systemSymbolName: "bubble.left.and.bubble.right", accessibilityDescription: nil)
    case .libraryItem: NSImage(systemSymbolName: "rectangle.stack", accessibilityDescription: nil)
    case .trigger: NSImage(systemSymbolName: "bolt", accessibilityDescription: nil)
    }
  }
}
