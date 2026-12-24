import ClaudeEngine
import ClaudeWorkspace

/// Sizes the batches of turns a transcript view builds at once, so a long conversation opens without building every turn.
public enum TranscriptRenderWindow {
  /// How many of the turns at `indices`, at most `limit`, fit in one batch of about 64 KB of source. Estimates work from the source
  /// text and block count. A batch always admits its first turn.
  public static func batchCount(in transcript: Transcript, indices: some Sequence<Int>, limit: Int) -> Int {
    let budget = 64 * 1024
    var remaining = budget
    var count = 0

    for index in indices.prefix(limit) {
      let turn = transcript.turns[index]
      var cost = 256 + bytes(in: turn.prompt ?? [])

      for item in turn.items {
        cost += 256

        switch item.content {
        case .text(let text), .thinking(let text): cost += text.utf8.count
        case .toolCall(let id): cost += bytes(in: transcript.toolCall(id)?.result ?? [])
        case .prompt(let blocks, _, _, _): cost += bytes(in: blocks)
        default: break
        }

        if cost >= budget { break }
      }

      if count > 0, cost > remaining { break }

      count += 1
      remaining -= cost
      if remaining <= 0 { break }
    }

    return count
  }

  private static func bytes(in blocks: [ContentBlock]) -> Int {
    blocks.reduce(0) { bytes, block in
      switch block {
      case .text(let text), .thinking(let text, _): bytes + text.utf8.count
      case .image, .document: bytes + 8192
      default: bytes + 256
      }
    }
  }
}
