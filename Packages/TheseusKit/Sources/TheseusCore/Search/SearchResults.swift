import Foundation

/// What an index item points at, as its identifier spells it.
public enum SearchTarget: Hashable, Sendable {
  /// One part of a turn's text, since a long turn is indexed in several.
  case turn(session: String, turn: Int, part: Int)
  /// A conversation, found by its title.
  case conversation(session: String)
  /// A library item, by its folder path.
  case libraryItem(folder: String)
  /// A trigger, by its file path.
  case trigger(file: String)

  /// Reads an identifier that ``identifier`` wrote. Nil for any other string.
  public init?(identifier: String) {
    let pieces = identifier.split(separator: "/", maxSplits: 1).map(String.init)
    guard pieces.count == 2 else { return nil }

    switch pieces[0] {
    case "turn":
      let fields = pieces[1].split(separator: "/")
      guard fields.count == 3, let turn = Int(fields[1]), let part = Int(fields[2]) else { return nil }

      self = .turn(session: String(fields[0]), turn: turn, part: part)
    case "conversation": self = .conversation(session: pieces[1])
    case "artifact": self = .libraryItem(folder: pieces[1])
    case "trigger": self = .trigger(file: pieces[1])
    default: return nil
    }
  }

  /// The index item's unique identifier, such as `turn/SESSION/3/0`.
  public var identifier: String {
    switch self {
    case .turn(let session, let turn, let part): "turn/\(session)/\(turn)/\(part)"
    case .conversation(let session): "conversation/\(session)"
    case .libraryItem(let folder): "artifact/\(folder)"
    case .trigger(let file): "trigger/\(file)"
    }
  }
}

/// One item a query found, with the light attributes the first query fetches.
public struct SearchHit: Equatable, Sendable {
  public var target: SearchTarget
  /// The project's folder path.
  public var project: String
  public var title: String
  public var date: Date?

  public init(target: SearchTarget, project: String, title: String, date: Date? = nil) {
    self.target = target
    self.project = project
    self.title = title
    self.date = date
  }
}

/// A result: a name match, or one session with every turn that matches, newest first, one hit per turn.
public struct SearchGroup: Equatable, Sendable {
  /// A name match's target, or the session's newest matching turn.
  public var target: SearchTarget
  public var project: String
  public var title: String
  public var date: Date?
  /// The session's matching turns, newest first. Empty for a name match.
  public var turns: [SearchHit] = []
}

/// Builds Spotlight queries from typed text and sorts and cuts what they find for the results list.
public enum SearchResults {
  /// A query that finds items whose text or title has every typed word at a word start, ignoring case and diacritics. A turn also needs
  /// one word in its text, since every turn carries its conversation's title and the conversation item stands for a title match. Nil
  /// for no words.
  public static func query(_ typed: String) -> String? {
    let words = self.words(typed).map(escaped)
    guard !words.isEmpty else { return nil }

    let each = words.map { "(textContent == \"\($0)*\"cdw || title == \"\($0)*\"cdw)" }
    let inText = words.map { "textContent == \"\($0)*\"cdw" } + ["conversation", "artifact", "trigger"].map { "theseusId == \"\($0)/*\"" }
    return (each + ["(" + inText.joined(separator: " || ") + ")"]).joined(separator: " && ")
  }

  /// Text inside a query's quotes, with its quotes, backslashes and wildcards taken literally.
  public static func escaped(_ text: String) -> String { text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"").replacing("*", with: "\\*") }

  /// The typed text split at whitespace.
  public static func words(_ typed: String) -> [String] { typed.split(whereSeparator: \.isWhitespace).map(String.init) }

  /// The results for `hits`, the window's `project` first and then the others. Names come first in each, then sessions newest first.
  /// A turn indexed in several parts keeps its first matching part. A conversation that also has matching turns lists only as them.
  public static func groups(_ hits: [SearchHit], project: String) -> [SearchGroup] {
    var turns: [String: [Int: SearchHit]] = [:]
    var names: [SearchGroup] = []

    for hit in hits {
      guard case .turn(let session, let turn, let part) = hit.target else {
        names.append(SearchGroup(target: hit.target, project: hit.project, title: hit.title, date: hit.date))
        continue
      }

      if let kept = turns[session]?[turn], case .turn(_, _, let keptPart) = kept.target, keptPart <= part { continue }

      turns[session, default: [:]][turn] = hit
    }

    let sessions = turns.values.compactMap { byTurn -> SearchGroup? in
      let sorted = byTurn.sorted { $0.key > $1.key }.map(\.value)
      guard let newest = sorted.first else { return nil }

      return SearchGroup(target: newest.target, project: newest.project, title: newest.title, date: newest.date, turns: sorted)
    }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    let order: (SearchGroup) -> Int = { group in
      switch group.target {
      case .libraryItem: 0
      case .trigger: 1
      case .conversation: 2
      case .turn: 3
      }
    }
    let shown = names.filter { name in
      guard case .conversation(let session) = name.target else { return true }

      return turns[session] == nil
    }
    let all = shown.sorted { order($0) != order($1) ? order($0) < order($1) : $0.title.localizedStandardCompare($1.title) == .orderedAscending } + sessions

    return all.filter { $0.project == project } + all.filter { $0.project != project }
  }

  /// About `length` characters of `text` on one line, starting a little before the first typed word that starts a word in it, and
  /// the ranges of every typed word's matches in what is kept. From `title` when only the title matches, and empty when neither does.
  public static func snippet(_ text: String, title: String, words: [String], length: Int = 160) -> (text: String, matches: [Range<String.Index>]) {
    for source in [text, title] {
      let line = source.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
      guard let first = words.compactMap({ wordStart($0, in: line) }).min() else { continue }

      var start = line.index(first, offsetBy: -12, limitedBy: line.startIndex) ?? line.startIndex

      // Starts at a word, unless that would drop the match.
      if start > line.startIndex, let space = line[start..<first].firstIndex(of: " ") { start = line.index(after: space) }

      let end = line.index(start, offsetBy: length, limitedBy: line.endIndex) ?? line.endIndex
      let cut = (start > line.startIndex ? "\u{2026}" : "") + line[start..<end] + (end < line.endIndex ? "\u{2026}" : "")
      return (cut, matches(of: words, in: cut))
    }

    return ("", [])
  }

  /// The ranges of every typed word's matches at a word start in `text`, in order.
  public static func matches(of words: [String], in text: String) -> [Range<String.Index>] {
    var matches: [Range<String.Index>] = []

    for word in words {
      var from = text.startIndex

      while let found = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
        if isWordStart(found.lowerBound, in: text) { matches.append(found) }

        from = found.upperBound
      }
    }

    return matches.sorted { $0.lowerBound < $1.lowerBound }
  }

  /// Where `word` first matches at a word start in `text`, the way Spotlight's `w` modifier matches.
  private static func wordStart(_ word: String, in text: String) -> String.Index? {
    var from = text.startIndex

    while let found = text.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<text.endIndex) {
      if isWordStart(found.lowerBound, in: text) { return found.lowerBound }

      from = found.upperBound
    }

    return nil
  }

  /// A word starts after a character that is not a letter or digit, and where a lowercase letter meets an uppercase one.
  private static func isWordStart(_ index: String.Index, in text: String) -> Bool {
    guard index > text.startIndex else { return true }

    let before = text[text.index(before: index)]
    let at = text[index]

    if !before.isLetter && !before.isNumber { return true }

    return before.isLowercase && at.isUppercase
  }
}
