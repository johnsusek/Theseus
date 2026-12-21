import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// The main thread as Markdown: the user's prompts, Claude's replies, and each tool call as its row sentence.
public func transcriptMarkdown(_ transcript: Transcript) -> String {
  var sections: [String] = []

  func prompt(_ blocks: [ContentBlock]?, origin: String?) {
    guard origin == nil || origin == "human", let blocks else { return }

    let text = blocks.text.withoutPromptNotices.trimmingCharacters(in: .whitespacesAndNewlines)

    if !text.isEmpty { sections.append("## User\n\n" + text) }
  }

  for turn in transcript.turns {
    prompt(turn.prompt, origin: turn.origin)

    for item in turn.items {
      switch item.content {
      case .text(let text) where !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty:
        sections.append("## Claude\n\n" + text)
      case .toolCall(let id):
        guard let call = transcript.toolCall(id) else { continue }

        sections.append("> " + [toolPhrase(for: phraseNames(call.name, input: call.input)[0]).past, toolTarget(call.name, input: call.input)].filter { !$0.isEmpty }.joined(separator: " "))
      case .prompt(let blocks, let origin, _, _):
        prompt(blocks, origin: origin)
      default:
        break
      }
    }
  }

  return sections.joined(separator: "\n\n") + "\n"
}
