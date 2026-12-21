import ClaudeWorkspace
import Foundation

// A regex literal is parsed and compiled each time its line runs, and these run for every row title, so they are built once. `Regex`
// is not marked Sendable, but it compiles its program once with an atomic swap, so sharing one across threads is safe.
nonisolated(unsafe) private let mention = /@\[([^\]\[\n]{1,120})\]/
nonisolated(unsafe) private let commandName = /<command-name>([^<]*)<\/command-name>/
nonisolated(unsafe) private let commandArguments = /<command-args>([\s\S]*?)<\/command-args>/

extension String {
  /// A prompt's lines as plain text for a list: a command run from the prompt as the command or its output, a slash command as typed,
  /// and a session mention as its title. Code fence lines are left out.
  public var promptLines: [String] {
    let prompt = unwrappedPrompt
    var text = prompt

    if let run = ShellRun(prompt: prompt) {
      text = run.command ?? run.output
    } else if let command = prompt.slashCommand {
      text = command
    }

    let lines = text.replacing(mention) { "@" + $0.1 }.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    return lines.filter { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("~~~") }
  }

  /// A slash command's prompt as typed, its name and arguments; nil for any other prompt.
  var slashCommand: String? {
    guard contains("<command-name>"), let name = firstMatch(of: commandName) else { return nil }

    let arguments = firstMatch(of: commandArguments).map { String($0.1) } ?? ""
    return [String(name.1), arguments].filter { !$0.isEmpty }.joined(separator: " ")
  }
}
