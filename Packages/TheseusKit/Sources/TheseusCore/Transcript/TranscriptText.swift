import Foundation

extension String {
  // A notification that lands mid-turn has no origin, so its tags are dropped here too.
  var withoutPromptNotices: String { replacing(/<(system-reminder|task-notification|local-command-caveat)>[\s\S]*?<\/\1>/, with: "") }

  /// The desktop app wraps pasted text in `<pasted_content id="...">` and repeats the id on the closing tag.
  public var withoutPasteTags: String { replacing(/<\/?pasted[_-]content(?:\s[^>]*)?>\n?/, with: "") }

  /// A prompt without what the desktop app does not show of it: notes for Claude, paste tags, a fork's instructions around its
  /// directive, and context sent ahead of it, which closes with its nonce.
  public var unwrappedPrompt: String {
    var prompt = withoutPromptNotices.withoutPasteTags

    if let fork = prompt.firstMatch(of: /^\s*<fork-boilerplate>[\s\S]*?<\/fork-boilerplate>\s*(\S[\s\S]*)/) { prompt = String(fork.1.trimmingPrefix("Your directive: ")) }

    if let context = prompt.firstMatch(of: /^\s*<session-context nonce="([0-9A-Za-z_-]{1,64})">/), let end = prompt.range(of: "</session-context nonce=\"\(context.1)\">", range: context.range.upperBound..<prompt.endIndex) {
      prompt = String(prompt[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    return prompt
  }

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

  /// The CLI wraps an output too large to keep whole in `<persisted-output>` or `<truncated-output>`, around a note and a preview;
  /// the desktop app shows what is inside.
  public var unwrappingOutput: String {
    guard let match = firstMatch(of: /^<(persisted-output|truncated-output)>\n([\s\S]*?)\n?<\/\1>\s*$/) else { return self }

    return String(match.2)
  }
}
