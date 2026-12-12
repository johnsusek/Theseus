import AppKit
import ClaudeEngine
import ClaudeWorkspace
import Observation
import TheseusCore

/// Topic names for the sidebar's Topics grouping, which Haiku picks and this keeps on disk by session id.
@MainActor @Observable
final class SidebarTopics {
  static let shared = SidebarTopics(file: URL.applicationSupportDirectory.appending(path: "Theseus/topics.json"))

  private struct Answer: Decodable {
    struct Assignment: Decodable {
      let id: String
      let topic: String
    }

    let assignments: [Assignment]
  }

  private static let batchSize = 100
  private static let system = "You sort a developer's Claude Code conversations about one project into topics. A topic names a part of the project, such as a feature, screen, component or subsystem, as a noun phrase of one to three words in title case, like \"Markdown Editor\", \"Start Page\" or \"Sidebar\". Never name what was done to that part: leave out verbs and aspects such as fixes, styling, colors, layout, performance or testing, so \"Markdown Editor Styling\" and \"Markdown Editor Performance\" are both \"Markdown Editor\". Prefer a broad topic that holds several conversations over a narrow one that holds a single conversation; a project usually needs about one topic per five conversations. Reuse an existing topic whenever one fits. Give every listed conversation exactly one topic."
  private static let schema: JSONValue = ["type": "object", "properties": ["assignments": ["type": "array", "items": ["type": "object", "properties": ["id": ["type": "string"], "topic": ["type": "string"]], "required": ["id", "topic"]]]], "required": ["assignments"]]

  private(set) var topics: [String: String] = [:]
  @ObservationIgnored private let file: URL
  /// Sessions already sent since Topics was last picked, so a failed or skipped one is not sent again on every redraw.
  @ObservationIgnored private var asked: Set<String> = []

  init(file: URL) {
    self.file = file
    guard let data = try? Data(contentsOf: file) else { return }

    do {
      topics = try JSONDecoder().decode([String: String].self, from: data)
    } catch {
      log.error("Topics file unreadable, starting over: \(error)")
    }
  }

  /// The known topics of `sessions` by session id. Sessions with none go to Haiku in batches, with the topics already in use.
  func topics(for sessions: [Session]) -> [String: String] {
    let missing = sessions.filter { topics[$0.id] == nil && !asked.contains($0.id) }

    if !missing.isEmpty {
      asked.formUnion(missing.map(\.id))
      let existing = Set(sessions.compactMap { topics[$0.id] })
      Task { await assign(missing, existing: existing) }
    }

    return topics
  }

  /// Picking Topics again sends every session that still has none.
  func retry() { asked = [] }

  private func assign(_ sessions: [Session], existing: Set<String>) async {
    var existing = existing

    for start in stride(from: 0, to: sessions.count, by: Self.batchSize) {
      let batch = Array(sessions[start..<min(start + Self.batchSize, sessions.count)])
      let ids = Set(batch.map(\.id))
      let known = existing.isEmpty ? "None yet." : existing.sorted().joined(separator: "; ")
      let instructions = "Existing topics: \(known)\n\nAssign a topic to each of these conversations, one JSON object per line:"

      do {
        let answer = try await sideQuery(instructions, sessions: batch, system: Self.system, schema: Self.schema, as: Answer.self)

        for assignment in answer.assignments where ids.contains(assignment.id) {
          let topic = assignment.topic.trimmingCharacters(in: .whitespacesAndNewlines)
          guard !topic.isEmpty else { continue }

          topics[assignment.id] = topic
          existing.insert(topic)
        }

        try save()
      } catch {
        showError(error, as: String(localized: .sidebarTopicsFailed), on: NSApp.mainWindow)
        return
      }
    }
  }

  private func save() throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(topics).write(to: file, options: .atomic)
  }
}
