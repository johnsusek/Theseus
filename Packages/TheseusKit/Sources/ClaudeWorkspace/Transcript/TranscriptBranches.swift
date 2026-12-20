import Foundation

/// The turns of a main transcript as a tree. A prompt sent again from an earlier point is written after the turns it replaces, which
/// stay in the file, so a conversation shows one path through the tree: the newest turn and the turns it follows.
struct TranscriptBranches: Sendable {
  struct Prompt: Sendable {
    let uuid: String
    /// The prompt of the turn this one follows, as an index into `prompts`. Nil for a conversation's first prompt.
    let previous: Int?
  }

  /// Every turn's opening prompt, in file order.
  private(set) var prompts: [Prompt] = []
  /// Whether any prompt was sent from a point other than the transcript's end.
  private(set) var isBranched = false
  /// The turn each line belongs to, as an index into `prompts`, or `unturned` for a line ahead of the first prompt.
  private var turns: [UUID: Int32] = [:]
  /// The turn of the line read last, which a line that follows no known line joins.
  private var current: Int?
  private static let unturned: Int32 = -1

  /// Takes in the lines' links and returns the turn of each, nil for a line ahead of the first prompt.
  mutating func index(_ entries: [Transcript.HistoryEntry]) -> [Int?] {
    entries.map { entry in
      var turn = current

      if let known = entry.parent.flatMap(UUID.init(uuidString:)).flatMap({ turns[$0] }) {
        turn = known == Self.unturned ? nil : Int(known)
      }

      if entry.opensTurn, let uuid = entry.uuid {
        if turn != prompts.indices.last { isBranched = true }

        prompts.append(Prompt(uuid: uuid, previous: turn))
        turn = prompts.count - 1
      }

      if let id = entry.uuid.flatMap(UUID.init(uuidString:)) { turns[id] = turn.map(Int32.init) ?? Self.unturned }

      current = turn
      return turn
    }
  }

  /// The newest turn, or with `pin` the newest turn on the branch that holds the prompt with that uuid.
  func leaf(pin: String?) -> Int? {
    guard let pin, let pinned = prompts.firstIndex(where: { $0.uuid == pin }) else { return prompts.indices.last }

    return prompts.indices.reversed().first { leaf in
      var turn: Int? = leaf

      // A turn's index is always above the one it follows.
      while let index = turn, index > pinned { turn = prompts[index].previous }

      return turn == pinned
    }
  }

  /// The turns a conversation that ends with `leaf` shows, oldest first.
  func path(to leaf: Int?) -> [Int] {
    var path: [Int] = []
    var turn = leaf

    while let index = turn {
      path.append(index)
      turn = prompts[index].previous
    }

    return path.reversed()
  }

  /// The lines to show of `entries`, whose turns are `turns`: those of the turns on `path` and those ahead of the first prompt.
  func shown(_ entries: [Transcript.HistoryEntry], in turns: [Int?], on path: [Int]) -> [Transcript.HistoryEntry] {
    guard isBranched else { return entries.filter { !$0.isLinkOnly } }

    let kept = Set(path)
    return zip(entries, turns).compactMap { entry, turn in
      guard !entry.isLinkOnly, turn.map(kept.contains) != false else { return nil }

      return entry
    }
  }

  /// The uuid of the first prompt on `path` that is not on the newest branch. Nil for a path that is the newest branch or the start of it.
  func firstOffNewestBranch(on path: [Int]) -> String? {
    guard isBranched else { return nil }

    let shared = zip(path, self.path(to: prompts.indices.last)).prefix { $0 == $1 }.count
    return shared < path.count ? prompts[path[shared]].uuid : nil
  }

  /// For each prompt on `path` that was sent more than once from the same point: the uuids of every version, in the order they were sent.
  func versions(on path: [Int]) -> [String: [String]] {
    guard isBranched else { return [:] }

    var followers: [Int?: [String]] = [:]

    for prompt in prompts { followers[prompt.previous, default: []].append(prompt.uuid) }

    var versions: [String: [String]] = [:]

    for index in path {
      guard let sent = followers[prompts[index].previous], sent.count > 1 else { continue }

      versions[prompts[index].uuid] = sent
    }

    return versions
  }
}
