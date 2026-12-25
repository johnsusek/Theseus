import Foundation

/// One piece of advice from the insights report that Claude Code's /insights command writes.
public struct CoachAdvice: Sendable, Equatable, Identifiable {
  /// The report's sections, in the order the Coach lists them.
  public enum Kind: String, Sendable, CaseIterable {
    case glance, friction, instruction, feature, pattern, horizon, win
  }

  public let kind: Kind
  public let title: String
  /// A line on what the advice is: where an instruction goes, what a feature does. Empty for a kind that has none.
  public let summary: String
  /// The advice itself.
  public let body: String
  /// The sessions the report cites for a friction.
  public let examples: [String]
  /// What the report offers to copy: an addition to CLAUDE.md, a feature's configuration or a prompt.
  public let snippet: String?

  public init(_ kind: Kind, title: String, summary: String = "", body: String, examples: [String] = [], snippet: String? = nil) {
    self.kind = kind
    self.title = title
    self.summary = summary
    self.body = body
    self.examples = examples
    self.snippet = snippet
  }

  public var id: String { kind.rawValue + "|" + title }
}

extension CoachAdvice {
  /// The advice in the report's markup, by kind. A section the report lacks gives none.
  static func all(in html: String) -> [CoachAdvice] {
    let page = html[...]
    let text = { (className: String, card: Substring) in ReportMarkup.firstText("div", class: className, in: card) }
    let cards = { (className: String, advice: (Substring) -> CoachAdvice) in
      ReportMarkup.elements("div", class: className, in: page).map(advice).filter { !$0.title.isEmpty }
    }

    // "<strong>What's working:</strong> You treat Claude like... <a href="#section-wins">Impressive Things You Did</a>"
    // The link to the report's own section trails the text and is no part of it.
    let glance = cards("glance-section") { card in
      let prose = card.range(of: "<a ").map { card[..<$0.lowerBound] } ?? card
      let label = ReportMarkup.elements("strong", in: prose).first.map { ReportMarkup.text($0) } ?? ""
      let body = ReportMarkup.text(prose).dropFirst(label.count).trimmingCharacters(in: .whitespaces)
      return CoachAdvice(.glance, title: label.trimmingCharacters(in: [":"]), body: body)
    }
    let friction = cards("friction-category") { card in
      let list = ReportMarkup.elements("ul", class: "friction-examples", in: card).first
      let examples = list.map { ReportMarkup.elements("li", in: $0).map { ReportMarkup.text($0) } } ?? []
      return CoachAdvice(.friction, title: text("friction-title", card), body: text("friction-desc", card), examples: examples)
    }
    // The checkbox's data-text is where the addition goes, then a written-out "\n\n", then the addition, which the code element
    // holds with its line breaks.
    let instruction = cards("claude-md-item") { card in
      let snippet = ReportMarkup.firstText("code", class: "cmd-code", in: card)
      let copied = ReportMarkup.attribute("data-text", in: card) ?? ""
      let place = copied.range(of: "\\n").map { String(copied[..<$0.lowerBound]) } ?? ""
      let heading = snippet.split(separator: "\n").first.map { $0.trimmingCharacters(in: ["#", "-", " "]) } ?? ""
      return CoachAdvice(.instruction, title: heading, summary: place, body: text("cmd-why", card), snippet: snippet)
    }
    let feature = cards("feature-card") { card in
      let snippet = ReportMarkup.firstText("code", class: "example-code", in: card)
      return CoachAdvice(.feature, title: text("feature-title", card), summary: text("feature-oneliner", card), body: text("feature-why", card), snippet: snippet.isEmpty ? nil : snippet)
    }
    let pattern = cards("pattern-card") { card in
      let snippet = ReportMarkup.firstText("code", class: "copyable-prompt", in: card)
      return CoachAdvice(.pattern, title: text("pattern-title", card), summary: text("pattern-summary", card), body: text("pattern-detail", card), snippet: snippet.isEmpty ? nil : snippet)
    }
    let horizon = cards("horizon-card") { card in
      let parts = ["horizon-possible", "horizon-tip"].map { text($0, card) }.filter { !$0.isEmpty }
      let prompt = ReportMarkup.elements("div", class: "pattern-prompt", in: card).first.flatMap { ReportMarkup.elements("code", in: $0).first }
      return CoachAdvice(.horizon, title: text("horizon-title", card), body: parts.joined(separator: "\n\n"), snippet: prompt.map { ReportMarkup.text($0) })
    }
    let win = cards("big-win") { card in
      CoachAdvice(.win, title: text("big-win-title", card), body: text("big-win-desc", card))
    }

    return glance + friction + instruction + feature + pattern + horizon + win
  }
}
