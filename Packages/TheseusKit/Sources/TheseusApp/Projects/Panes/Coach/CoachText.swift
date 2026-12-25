import AppKit
import TheseusCore
import TheseusUI

/// A row of the Coach pane: a piece of the report's advice, or a conversation the report counted.
enum CoachRow: Equatable {
  case advice(CoachAdvice)
  /// `title` is the conversation's own where the workspace still lists it, else its first prompt.
  case session(CoachSession, title: String)

  var id: String {
    switch self {
    case .advice(let advice): advice.id
    case .session(let session, _): session.id
    }
  }

  var title: String {
    switch self {
    case .advice(let advice): advice.title
    case .session(_, let title): title
    }
  }

  var advice: CoachAdvice? { if case .advice(let advice) = self { advice } else { nil } }

  var session: CoachSession? { if case .session(let session, _) = self { session } else { nil } }

  /// The kind's mark for advice, and for a conversation how it came out.
  var mark: Mark {
    switch self {
    case .advice(let advice): advice.kind.mark
    case .session(let session, _): session.outcomeMark ?? Mark(symbol: "bubble.left", label: String(localized: .projectsCoachNotJudged))
    }
  }

  /// Whether this conversation lists before `other` under the column with id `key`, going up.
  func precedes(_ other: CoachRow, by key: String) -> Bool {
    guard let first = session, let second = other.session else { return false }

    switch key {
    case "outcome": return first.outcomeRank < second.outcomeRank
    case "conversation": return title.localizedStandardCompare(other.title) == .orderedAscending
    case "friction": return first.frictionCount < second.frictionCount
    case "toolErrors": return first.toolErrors < second.toolErrors
    case "interruptions": return first.interruptions < second.interruptions
    case "project": return first.projectName.localizedStandardCompare(second.projectName) == .orderedAscending
    default: return (first.start ?? .distantPast) < (second.start ?? .distantPast)
    }
  }
}

extension CoachAdvice.Kind {
  var title: String {
    switch self {
    case .glance: String(localized: .projectsCoachKindGlance)
    case .friction: String(localized: .projectsCoachKindFriction)
    case .instruction: String(localized: .projectsCoachKindInstruction)
    case .feature: String(localized: .projectsCoachKindFeature)
    case .pattern: String(localized: .projectsCoachKindPattern)
    case .horizon: String(localized: .projectsCoachKindHorizon)
    case .win: String(localized: .projectsCoachKindWin)
    }
  }

  var mark: Mark {
    switch self {
    case .glance: Mark(symbol: "eye", label: title)
    case .friction: Mark(symbol: "exclamationmark.triangle.fill", tint: .systemYellow, label: title)
    case .instruction: Mark(symbol: "doc.plaintext", label: title)
    case .feature: Mark(symbol: "sparkles", label: title)
    case .pattern: Mark(symbol: "lightbulb", label: title)
    case .horizon: Mark(symbol: "binoculars", label: title)
    case .win: Mark(symbol: "trophy", tint: .systemGreen, label: title)
    }
  }
}

extension CoachAdvice {
  /// The advice on one line, for the table.
  var line: String { (summary.isEmpty ? body : summary).replacing("\n", with: " ") }

  /// The draft a conversation starts with to act on the advice, nil for advice with nothing to copy: an instruction after where
  /// the report says it goes, a feature's example under its name, or the report's own prompt.
  var prompt: String? {
    guard let snippet else { return nil }

    switch kind {
    case .instruction: return summary.isEmpty ? String(localized: .projectsCoachPromptInstruction(text: snippet)) : summary + "\n\n" + snippet
    case .feature: return String(localized: .projectsCoachPromptFeature(feature: title, example: snippet))
    default: return snippet
    }
  }
}

extension CoachSession {
  var projectName: String { (project as NSString).lastPathComponent }

  /// How the report judged the outcome, nil for a conversation it did not judge.
  var outcomeMark: Mark? {
    guard let judgment else { return nil }

    switch judgment.outcome {
    case "fully_achieved": return Mark(symbol: "checkmark.circle.fill", tint: .systemGreen, label: String(localized: .projectsCoachOutcomeAchieved))
    case "mostly_achieved": return Mark(symbol: "checkmark.circle", tint: .systemGreen, label: String(localized: .projectsCoachOutcomeMostly))
    case "partially_achieved": return Mark(symbol: "circle.lefthalf.filled", tint: .systemYellow, label: String(localized: .projectsCoachOutcomePartly))
    case "not_achieved": return Mark(symbol: "xmark.circle.fill", tint: .systemRed, label: String(localized: .projectsCoachOutcomeNot))
    default: return Mark(symbol: "questionmark.circle", label: String(localized: .projectsCoachOutcomeUnclear))
    }
  }

  /// The outcome's place worst first: not achieved, partly, unclear, mostly, achieved, then the conversations not judged.
  var outcomeRank: Int {
    guard let judgment else { return 5 }

    return ["not_achieved": 0, "partially_achieved": 1, "mostly_achieved": 3, "fully_achieved": 4][judgment.outcome] ?? 2
  }

  /// "Wrong approach (2), Buggy code": each friction by the report's name for it as a phrase, the most frequent first.
  var frictionText: String {
    let counted = (judgment?.friction ?? [:]).sorted { ($1.value, $0.key) < ($0.value, $1.key) }

    return counted.map { name, count in
      let phrase = name.replacing("_", with: " ")
      let shown = phrase.prefix(1).uppercased() + phrase.dropFirst()
      return count > 1 ? String(localized: .projectsCoachFrictionCount(name: shown, count: count)) : shown
    }.formatted(.list(type: .and, width: .narrow))
  }

  /// "12 prompts, 9 min, 3 tool errors, 2 commits, +108 -0 lines", with the counts of nothing left out.
  var countsText: String {
    var parts = [String(localized: .projectsCoachPrompts(count: prompts)), String(localized: .projectsCoachMinutes(count: minutes))]

    if toolErrors > 0 { parts.append(String(localized: .projectsCoachToolErrors(count: toolErrors))) }

    if interruptions > 0 { parts.append(String(localized: .projectsCoachInterruptions(count: interruptions))) }

    if commits > 0 { parts.append(String(localized: .projectsCoachCommits(count: commits))) }

    if linesAdded + linesRemoved > 0 { parts.append(String(localized: .projectsCoachLines(added: linesAdded, removed: linesRemoved))) }

    return parts.formatted(.list(type: .and, width: .narrow))
  }
}
