import ClaudeWorkspace

/// Keeps the prose elements that a streaming update would otherwise build again.
final class RunningProseCache {
  enum Source: Equatable {
    case reply(String)
    case thought(String)
  }

  struct Layout: Equatable {
    let turn: Int?
    let runs: [ShellRun]
    let toggled: Set<String>
  }

  private var layout: Layout?
  private var entries: [String: (source: Source, elements: [TranscriptElement])] = [:]

  func prepare(_ next: Layout?) {
    guard next != layout else { return }

    layout = next
    entries = [:]
  }

  func elements(id: String, source: Source, build: () -> [TranscriptElement]) -> [TranscriptElement] {
    if let cached = entries[id], cached.source == source { return cached.elements }

    let elements = build()
    entries[id] = (source, elements)
    return elements
  }
}
