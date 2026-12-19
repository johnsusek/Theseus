import Foundation

/// Fields Core Spotlight can replace independently of a transcript's text.
struct SearchMetadata: Codable, Equatable {
  let project: String
  let projectName: String
  let titles: [String: String]

  init(_ source: SearchSource) {
    project = source.project.path
    projectName = source.projectName
    titles = Dictionary(source.agents.map { ($0.id, $0.title) } + [(source.id, source.title)]) { _, newest in newest }
  }

  /// Updates only existing items whose metadata changed. Full submissions already carry the latest metadata.
  func updates(from previous: SearchMetadata?, indexed: [String: SearchIndexed], excluding submitted: Set<String>) -> [(identifier: String, title: String)] {
    let moved = previous?.project != project || previous?.projectName != projectName

    return indexed.flatMap { session, conversation -> [(String, String)] in
      guard let title = titles[session], moved || previous?.titles[session] != title else { return [] }

      return conversation.identifiers(session: session).compactMap { submitted.contains($0) ? nil : ($0, title) }
    }
  }
}

/// The transcript files and the agent calls that select their text.
struct SearchTranscriptLayout: Codable, Equatable {
  struct Agent: Codable, Equatable {
    let id: String
    let call: String
    let path: String?
  }

  let session: String
  let agents: [Agent]

  init(_ source: SearchSource) {
    session = source.id
    agents = source.agents.map { Agent(id: $0.id, call: $0.toolUseId, path: $0.file?.path) }
  }
}
