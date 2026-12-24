import ClaudeWorkspace
import Foundation

/// One turn's text as the collapsed transcript shows it, for the search index.
public struct TurnText: Equatable {
  /// The turn's number in its transcript.
  public var turn: Int
  /// When the turn started.
  public var date: Date?
  /// The turn's prompt, which a result row and system Spotlight show under the title.
  public var prompt: String
  /// Every element's words, one per line.
  public var text: String

  public init(turn: Int, date: Date? = nil, prompt: String, text: String) {
    self.turn = turn
    self.date = date
    self.prompt = prompt
    self.text = text
  }
}

/// What a transcript shows with every disclosure collapsed, by turn. Long prompts count whole; text only an opened row shows does not.
public enum SearchText {
  /// Bumped whenever `turns(of:)` changes what it returns, which reads every transcript again and resubmits the turns whose text changed.
  public static let version = 1
  /// The most characters an index item holds. Spotlight stalls on items much larger than this.
  public static let partLimit = 8000

  /// The text of each turn that shows any, in transcript order.
  public static func turns(of transcript: Transcript) -> [TurnText] {
    var builder = TranscriptBuilder()
    let elements = builder.elements(for: TranscriptInput(transcript: transcript))
    var texts: [Int: [String]] = [:]
    var prompts: [Int: String] = [:]

    for element in elements {
      guard let turn = element.turn, let text = text(of: element.kind), !text.isEmpty else { continue }

      texts[turn, default: []].append(text)

      if prompts[turn] == nil, case .prompt(let prompt, _, _, _, _) = element.kind { prompts[turn] = prompt }
    }

    return transcript.turns.compactMap { turn in
      guard let lines = texts[turn.id] else { return nil }

      return TurnText(turn: turn.id, date: turn.startedAt, prompt: prompts[turn.id] ?? "", text: lines.joined(separator: "\n"))
    }
  }

  /// The words an element shows. Nil for what is only shown expanded, on hover or while a turn runs, and for pictures.
  public static func text(of kind: TranscriptElement.Kind) -> String? {
    switch kind {
    case .prompt(let text, _, let files, _, _):
      return ([text] + files.map(\.lastPathComponent)).filter { !$0.isEmpty }.joined(separator: "\n")
    case .notice(_, let text, _, _, _, _):
      return text
    case .reply(let markdown), .thought(let markdown):
      return plain(markdown)
    case .tool(let row):
      return [row.verb, row.target].filter { !$0.isEmpty }.joined(separator: " ")
    case .group(let row):
      return row.summary
    case .shell(let command, let output):
      return [command, output].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    case .question(let questions):
      return questions.flatMap { [$0.question, $0.answer].compactMap { $0 } }.joined(separator: "\n")
    case .review(let card):
      return ([card.heading] + card.findings.map(\.title)).joined(separator: "\n")
    case .ask(let question, _):
      return question
    case .page(let card):
      return card.place
    case .file(let sent):
      return URL(filePath: sent.path).lastPathComponent
    case .nextStep(let step):
      return [step.recap, step.ask].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    case .heading(let text, _):
      return text
    case .attachments(_, let files):
      return files.map(\.lastPathComponent).joined(separator: "\n")
    case .detail, .footer, .versions, .activity, .status, .permission, .tasks, .image, .widget, .sendNow, .gallery:
      return nil
    }
  }

  /// Markdown as the words it shows: no fences, heading marks, emphasis or link targets, and a `<details>` link as its summary.
  /// Fenced code stays as written, since its `*` and `_` are not emphasis.
  public static func plain(_ markdown: String) -> String {
    let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
    var shown: [String] = []
    var prose: [Substring] = []
    var fence = MarkdownFence()

    // The prose between two fences is parsed as one piece, so emphasis that spans lines still closes.
    func closeProse() {
      guard !prose.isEmpty else { return }

      let source = prose.joined(separator: "\n")

      do {
        shown.append(String(try AttributedString(markdown: source, options: options).characters))
      } catch {
        shown.append(source)
      }

      prose = []
    }

    for line in markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
      switch fence.consume(line) {
      case .opening: closeProse()
      case .closing: break
      case .code: shown.append(String(line))
      case .prose: prose.append(line.replacing(/^\s{0,3}#{1,6}\s+/, with: ""))
      }
    }

    closeProse()
    return shown.joined(separator: "\n").replacing("\u{25B8} ", with: "").replacing("\u{25BE} ", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// `text` in pieces of at most `limit` characters, cut at line ends where it can be, each repeating the line before it.
  public static func parts(_ text: String, limit: Int = partLimit) -> [String] {
    guard text.count > limit else { return [text] }

    let lines = text.split(separator: "\n", omittingEmptySubsequences: false).flatMap { line in
      stride(from: 0, to: max(line.count, 1), by: limit / 2).map { offset in String(line.dropFirst(offset).prefix(limit / 2)) }
    }
    var parts: [String] = []
    var current: [String] = []
    var count = 0

    for line in lines {
      if count + line.count > limit, let last = current.last {
        parts.append(current.joined(separator: "\n"))
        current = [last]
        count = last.count + 1
      }

      current.append(line)
      count += line.count + 1
    }

    if !current.isEmpty { parts.append(current.joined(separator: "\n")) }

    return parts
  }
}
