import ClaudeWorkspace

/// Keeps the prose elements that a streaming update would otherwise build again, while the running turn's layout holds.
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
  let elements = KeyedMemo<String, Source, [TranscriptElement]>()

  func prepare(_ next: Layout?) {
    guard next != layout else { return }

    layout = next
    elements.removeAll()
  }
}
