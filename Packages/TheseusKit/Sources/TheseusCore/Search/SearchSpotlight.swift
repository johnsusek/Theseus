@preconcurrency import CoreSpotlight
import Foundation

/// Queries the Core Spotlight index the indexer keeps.
public enum SearchSpotlight {
  /// Every item that has each typed word at a word start, with only the attributes a row needs.
  public static func hits(_ typed: String) async throws -> [SearchHit] {
    guard let query = SearchResults.query(typed) else { return [] }

    return try await run(query, fetching: ["title", "contentCreationDate", SearchKey.project.keyName]).compactMap { item in
      let attributes = item.attributeSet
      guard let target = SearchTarget(identifier: item.uniqueIdentifier), let project = attributes.value(forCustomKey: SearchKey.project) as? String else { return nil }

      return SearchHit(target: target, project: project, title: attributes.title ?? "", date: attributes.contentCreationDate)
    }
  }

  /// The stored text of each of `targets`, for their rows' snippets.
  public static func texts(of targets: [SearchTarget]) async throws -> [SearchTarget: String] {
    try await turnTexts(of: targets).mapValues(\.text)
  }

  /// The stored text of each of `targets` with the first 300 characters of its turn's prompt, which a turn's first part starts with.
  public static func turnTexts(of targets: [SearchTarget]) async throws -> [SearchTarget: (prompt: String, text: String)] {
    guard !targets.isEmpty else { return [:] }

    let query = targets.map { "\(SearchKey.id.keyName) == \"\(SearchResults.escaped($0.identifier))\"" }.joined(separator: " || ")
    var texts: [SearchTarget: (prompt: String, text: String)] = [:]

    for item in try await run(query, fetching: ["contentDescription", SearchKey.text.keyName]) {
      guard let target = SearchTarget(identifier: item.uniqueIdentifier), let text = item.attributeSet.value(forCustomKey: SearchKey.text) as? String else { continue }

      texts[target] = (item.attributeSet.contentDescription ?? "", text)
    }

    return texts
  }

  /// Runs a query, which a cancelled task stops.
  private static func run(_ query: String, fetching attributes: [String]) async throws -> [CSSearchableItem] {
    let context = CSSearchQueryContext()
    context.fetchAttributes = attributes
    let search = CSSearchQuery(queryString: query, queryContext: context)

    return try await withTaskCancellationHandler {
      var items: [CSSearchableItem] = []

      for try await result in search.results {
        try Task.checkCancellation()
        items.append(result.item)
      }

      return items
    } onCancel: {
      search.cancel()
    }
  }
}
