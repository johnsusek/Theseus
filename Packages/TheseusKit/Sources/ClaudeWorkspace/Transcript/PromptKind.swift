import Foundation

/// What a user message's text holds, read once where the transcript is read: a command the user ran, and the CLI's notices that
/// background tasks ended.
public struct PromptKind: Sendable, Hashable {
  /// A command run from the prompt field, read from the text as written.
  public let shell: ShellRun?
  /// The command read from the text the desktop app shows, after the notes, paste tags and context around it are taken off.
  public let shownShell: ShellRun?
  /// Each `<task-notification>` block that names its task, read from the text as written.
  public let notices: [TaskNotice]

  /// Reads a user message's text.
  public init(_ text: String) {
    shell = ShellRun(prompt: text)
    // Most prompts hold no command or notice, and unwrapping or the pattern would read the whole of a long one.
    shownShell = text.contains("<bash-") ? ShellRun(prompt: text.unwrappedPrompt) : nil
    notices = text.contains("<task-notification>") ? text.matches(of: /<task-notification>([\s\S]*?)<\/task-notification>/).compactMap { TaskNotice(String($0.1)) } : []
  }
}

/// One `<task-notification>` block: the CLI's word that a background agent, command or monitor ended.
public struct TaskNotice: Sendable, Hashable {
  /// The CLI's id for the task that ended.
  public let taskId: String
  /// `completed`, `failed` or `killed`.
  public let status: String?
  /// One line, such as `Agent "Scan" finished`.
  public let summary: String?
  /// How long the task ran, from `<duration_ms>`.
  public let duration: Duration?
  /// The branch and folder of the worktree an agent worked in.
  public let worktreeBranch: String?
  public let worktreePath: String?
  /// The report the notice carries, trimmed; empty without one.
  public let report: String

  /// Nil for a block that names no task.
  init?(_ body: String) {
    guard let taskId = body.firstMatch(of: /<task-id>([^<]+)<\/task-id>/) else { return nil }

    self.taskId = String(taskId.1)
    status = body.firstMatch(of: /<status>([^<]+)<\/status>/).map { String($0.1) }
    summary = body.firstMatch(of: /<summary>([^<]*)<\/summary>/).map { String($0.1) }
    duration = body.firstMatch(of: /<duration_ms>(\d+)<\/duration_ms>/).flatMap { Int($0.1) }.map { .milliseconds($0) }
    worktreeBranch = body.firstMatch(of: /<worktreeBranch>([^<]+)<\/worktreeBranch>/).map { String($0.1) }
    worktreePath = body.firstMatch(of: /<worktreePath>([^<]+)<\/worktreePath>/).map { String($0.1) }
    report = body.firstMatch(of: /<result>([\s\S]*?)<\/result>/).map { String($0.1).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
  }
}

/// A command the user ran from the desktop app, which records it as a prompt of its own: `<bash-input>` with its output. A command
/// run remotely records only its output and `<bash-exit-code>`.
public struct ShellRun: Sendable, Hashable {
  /// The command, with HTML entities decoded; nil when only the output was recorded.
  public var command: String?
  /// Standard output and standard error on separate lines, then `Exit code N` when the command failed.
  public var output: String

  /// Reads a prompt that starts with `<bash-input>` or `<bash-stdout>`; nil for any other prompt.
  public init?(prompt: String?) {
    guard let prompt, prompt.hasPrefix("<bash-input>") || prompt.hasPrefix("<bash-stdout>") else { return nil }
    guard let match = prompt.firstMatch(of: /^(?:<bash-input>([\s\S]*?)<\/bash-input>)?(?:<bash-stdout>([\s\S]*?)<\/bash-stdout>)?(?:<bash-stderr>([\s\S]*?)<\/bash-stderr>)?(?:<bash-exit-code>(\d+)<\/bash-exit-code>)?/) else { return nil }

    let entities = [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")]
    let decode = { (text: String) in entities.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }.trimmingCharacters(in: .whitespacesAndNewlines) }
    command = match.1.map { decode(String($0)) }
    let failed = match.4.flatMap { Int($0) }.flatMap { $0 == 0 ? nil : "Exit code \($0)" }
    output = ([match.2, match.3].compactMap { $0 }.map { decode(String($0).unwrappingOutput) } + [failed].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: "\n")
  }

  /// The prompt the desktop app sends for a command run in its terminal: the command and its output, escaped, and the exit status
  /// when it is not 0.
  public static func prompt(command: String, output: String, status: Int32?) -> String {
    let escape = { (text: String) in text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;") }
    let exit = status.flatMap { $0 == 0 ? nil : "<bash-exit-code>\($0)</bash-exit-code>" } ?? ""
    return "<bash-input>\(escape(command))</bash-input><bash-stdout>\(escape(output))</bash-stdout><bash-stderr></bash-stderr>\(exit)"
  }
}

// A regex literal is parsed and compiled each time its line runs, and these run for every row title, so they are built once. `Regex`
// is not marked Sendable, but it compiles its program once with an atomic swap, so sharing one across threads is safe.
nonisolated(unsafe) private let noticeBlock = /<(system-reminder|task-notification|local-command-caveat)>[\s\S]*?<\/\1>/
nonisolated(unsafe) private let pasteTag = /<\/?pasted[_-]content(?:\s[^>]*)?>\n?/
nonisolated(unsafe) private let forkDirective = /^\s*<fork-boilerplate>[\s\S]*?<\/fork-boilerplate>\s*(\S[\s\S]*)/
nonisolated(unsafe) private let sessionContext = /^\s*<session-context nonce="([0-9A-Za-z_-]{1,64})">/

extension String {
  // A notification that lands mid-turn has no origin, so its tags are dropped here too.
  /// The text without its `<system-reminder>`, `<task-notification>` and `<local-command-caveat>` blocks.
  public var withoutPromptNotices: String {
    guard contains("<system-reminder>") || contains("<task-notification>") || contains("<local-command-caveat>") else { return self }

    return replacing(noticeBlock, with: "")
  }

  /// The desktop app wraps pasted text in `<pasted_content id="...">` and repeats the id on the closing tag.
  public var withoutPasteTags: String { contains("pasted") ? replacing(pasteTag, with: "") : self }

  /// A prompt without what the desktop app does not show of it: notes for Claude, paste tags, a fork's instructions around its
  /// directive, and context sent ahead of it, which closes with its nonce.
  public var unwrappedPrompt: String {
    var prompt = withoutPromptNotices.withoutPasteTags

    if let fork = prompt.firstMatch(of: forkDirective) { prompt = String(fork.1.trimmingPrefix("Your directive: ")) }

    if let context = prompt.firstMatch(of: sessionContext), let end = prompt.range(of: "</session-context nonce=\"\(context.1)\">", range: context.range.upperBound..<prompt.endIndex) {
      prompt = String(prompt[end.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    return prompt
  }

  /// The CLI wraps an output too large to keep whole in `<persisted-output>` or `<truncated-output>`, around a note and a preview;
  /// the desktop app shows what is inside.
  public var unwrappingOutput: String {
    guard let match = firstMatch(of: /^<(persisted-output|truncated-output)>\n([\s\S]*?)\n?<\/\1>\s*$/) else { return self }

    return String(match.2)
  }
}
