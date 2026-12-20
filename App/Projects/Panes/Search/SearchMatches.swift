import Foundation
import Observation
import TheseusCore

/// The Search pane's query and the turns it found in every project, which the table lists and the window's subtitle counts.
@MainActor @Observable
final class SearchMatches {
  /// The words of the last query that finished, and one hit per turn that holds them, with the turn's first matching part.
  struct Found: Equatable {
    var words: [String] = []
    var turns: [SearchHit] = []
  }

  private(set) var found = Found()
  @ObservationIgnored private var typed = ""
  @ObservationIgnored private var searching: Task<Void, Never>?

  /// Runs `typed` through Spotlight a moment after the last keystroke.
  func search(_ typed: String) {
    guard typed != self.typed else { return }

    self.typed = typed
    searching?.cancel()
    let words = SearchResults.words(typed)

    guard !words.isEmpty else {
      found = Found()
      return
    }

    searching = Task { [weak self] in
      do {
        try await Task.sleep(for: .milliseconds(150))
      } catch {
        return
      }

      var hits: [SearchHit] = []

      do {
        hits = try await SearchSpotlight.hits(typed)
      } catch is CancellationError {
        return
      } catch {
        log.error("Search failed: \(error.localizedDescription, privacy: .public)")
      }

      guard !Task.isCancelled, let self else { return }

      let next = Found(words: words, turns: SearchResults.groups(hits, project: "").flatMap(\.turns))

      if next != found { found = next }
    }
  }
}
