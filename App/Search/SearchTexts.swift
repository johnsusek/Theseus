import AppKit
import TheseusCore

/// The stored prompt start and text of the turns a list showed, fetched from the index together once the list has drawn them, for
/// their snippets.
@MainActor
final class SearchTexts {
  private var texts: [SearchTarget: (prompt: String, text: String)] = [:]
  private var wanted: Set<SearchTarget> = []
  private var fetching: Task<Void, Never>?
  /// Texts arrived for these turns, whose rows draw again.
  var onFetch: (Set<SearchTarget>) -> Void = { _ in }

  /// The turn's text as fetched so far, nil before it arrives.
  subscript(target: SearchTarget) -> (prompt: String, text: String)? { texts[target] }

  /// The turn's text, which a row about to draw asks for when it has not arrived yet.
  func want(_ target: SearchTarget) -> (prompt: String, text: String)? {
    if let found = texts[target] { return found }

    wanted.insert(target)

    if fetching == nil { fetch() }

    return nil
  }

  /// Forgets every text, for a new query.
  func reset() {
    texts = [:]
    wanted = []
    fetching?.cancel()
    fetching = nil
  }

  private func fetch() {
    fetching = Task { [weak self] in
      await Task.yield()

      // Turns that come on screen during a fetch go in the next one.
      while let self, !Task.isCancelled, !wanted.isEmpty {
        let targets = wanted
        var fetched: [SearchTarget: (prompt: String, text: String)] = [:]
        wanted = []

        do {
          fetched = try await SearchSpotlight.turnTexts(of: Array(targets))
        } catch is CancellationError {
          return
        } catch {
          log.error("Search snippets failed: \(error.localizedDescription, privacy: .public)")
        }

        guard !Task.isCancelled else { return }

        // A turn whose text could not be fetched keeps empty text, so its row does not ask again on every draw.
        for target in targets { texts[target] = fetched[target] ?? ("", "") }

        onFetch(targets)
      }

      guard !Task.isCancelled else { return }

      self?.fetching = nil
    }
  }

  /// `text` with `matches` in bold.
  static func emphasized(_ text: String, matches: [Range<String.Index>], size: CGFloat, color: NSColor) -> NSAttributedString {
    let shown = NSMutableAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color])

    for match in matches { shown.addAttributes([.font: NSFont.boldSystemFont(ofSize: size), .foregroundColor: NSColor.labelColor], range: NSRange(match, in: text)) }

    return shown
  }
}
