import ClaudeWorkspace
import Foundation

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

    let lines = text.replacing(/@\[([^\]\[\n]{1,120})\]/) { "@" + $0.1 }.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
    return lines.filter { !$0.isEmpty && !$0.hasPrefix("```") && !$0.hasPrefix("~~~") }
  }

  /// A slash command's prompt as typed, its name and arguments; nil for any other prompt.
  var slashCommand: String? {
    guard let name = firstMatch(of: /<command-name>([^<]*)<\/command-name>/) else { return nil }

    let arguments = firstMatch(of: /<command-args>([\s\S]*?)<\/command-args>/).map { String($0.1) } ?? ""
    return [String(name.1), arguments].filter { !$0.isEmpty }.joined(separator: " ")
  }
}
