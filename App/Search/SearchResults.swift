import Foundation

/// What an index item or a file name match points at, as its identifier spells it.
enum SearchTarget: Hashable, Sendable {
  case turn(session: String, turn: Int, part: Int)
  case artifact(folder: String)
  case trigger(file: String)
  case file(path: String)

  init?(identifier: String) {
    let pieces = identifier.split(separator: "/", maxSplits: 1).map(String.init)
    guard pieces.count == 2 else { return nil }

    switch pieces[0] {
    case "turn":
      let fields = pieces[1].split(separator: "/")
      guard fields.count == 3, let turn = Int(fields[1]), let part = Int(fields[2]) else { return nil }

      self = .turn(session: String(fields[0]), turn: turn, part: part)
    case "artifact": self = .artifact(folder: pieces[1])
    case "trigger": self = .trigger(file: pieces[1])
    default: return nil
    }
  }

  var identifier: String {
    switch self {
    case .turn(let session, let turn, let part): "turn/\(session)/\(turn)/\(part)"
    case .artifact(let folder): "artifact/\(folder)"
    case .trigger(let file): "trigger/\(file)"
    case .file(let path): "file/\(path)"
    }
  }
}

/// One item a query found, with the light attributes the first query fetches.
struct SearchHit: Equatable, Sendable {
  var target: SearchTarget
  /// The project's folder path.
  var project: String
  var title: String
  var date: Date?
}

/// A row of the results: a name match, or one session with its newest matching turn and how many of its turns match.
struct SearchRow: Equatable, Sendable {
  var target: SearchTarget
  var project: String
  var title: String
  var date: Date?
  var turns = 0
}

enum SearchResults {
  /// A query that finds items whose text or title has every typed word at a word start, ignoring case and diacritics. Nil for no words.
  static func query(_ typed: String) -> String? {
    let words = self.words(typed)
    guard !words.isEmpty else { return nil }

    return words.map { "(textContent == \"\(escaped($0))*\"cdw || title == \"\(escaped($0))*\"cdw)" }.joined(separator: " && ")
  }

  /// Text inside a query's quotes, with its quotes, backslashes and wildcards taken literally.
  static func escaped(_ text: String) -> String { text.replacing("\\", with: "\\\\").replacing("\"", with: "\\\"").replacing("*", with: "\\*") }

  static func words(_ typed: String) -> [String] { typed.split(whereSeparator: \.isWhitespace).map(String.init) }

  /// The rows for `hits` in two sections, the window's `project` and the others. Names come first in each, then sessions newest first.
  static func rows(_ hits: [SearchHit], project: String) -> (here: [SearchRow], other: [SearchRow]) {
    var sessions: [String: SearchRow] = [:]
    var turns: [String: Set<Int>] = [:]
    var names: [SearchRow] = []

    for hit in hits {
      guard case .turn(let session, let turn, _) = hit.target else {
        names.append(SearchRow(target: hit.target, project: hit.project, title: hit.title, date: hit.date))
        continue
      }

      turns[session, default: []].insert(turn)

      if let kept = sessions[session], case .turn(_, let keptTurn, _) = kept.target, keptTurn >= turn { continue }

      sessions[session] = SearchRow(target: hit.target, project: hit.project, title: hit.title, date: hit.date)
    }

    let conversations = sessions.map { session, row in
      var row = row
      row.turns = turns[session]?.count ?? 0
      return row
    }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    let order: (SearchRow) -> Int = { row in
      switch row.target {
      case .file: 0
      case .artifact: 1
      case .trigger: 2
      case .turn: 3
      }
    }
    let all = names.sorted { order($0) != order($1) ? order($0) < order($1) : $0.title.localizedStandardCompare($1.title) == .orderedAscending } + conversations

    return (all.filter { $0.project == project }, all.filter { $0.project != project })
  }

  /// About `length` characters of `text` on one line, starting a little before the first typed word that starts a word in it, and
  /// the ranges of every typed word's matches in what is kept. The text's start when no word matches.
  static func snippet(_ text: String, words: [String], length: Int = 160) -> (text: String, matches: [Range<String.Index>]) {
    let line = text.replacing(/\s+/, with: " ").trimmingCharacters(in: .whitespaces)
    let first = words.compactMap { wordStart($0, in: line) }.min()
    var start = line.startIndex

    if let first {
      start = line.index(first, offsetBy: -30, limitedBy: line.startIndex) ?? line.startIndex

      // Starts at a word, unless that would drop the match.
      if start > line.startIndex, let space = line[start..<first].firstIndex(of: " ") { start = line.index(after: space) }
    }

    let end = line.index(start, offsetBy: length, limitedBy: line.endIndex) ?? line.endIndex
    let cut = (start > line.startIndex ? "\u{2026}" : "") + line[start..<end] + (end < line.endIndex ? "\u{2026}" : "")
    var matches: [Range<String.Index>] = []

    for word in words {
      var from = cut.startIndex

      while let found = cut.range(of: word, options: [.caseInsensitive, .diacriticInsensitive], range: from..<cut.endIndex) {
        if isWordStart(found.lowerBound, in: cut) { matches.append(found) }

        from = found.upperBound
      }
    }

    return (cut, matches.sorted { $0.lowerBound < $1.lowerBound })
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

  /// Files, not folders, under `root` whose name holds every typed word, leaving out `skipped` names and `ignored` paths, up to `limit` of them.
  static func files(_ typed: String, root: URL, skipped: Set<String>, ignored: Set<String>, limit: Int = 20) -> [URL] {
    let words = self.words(typed)
    var found: [URL] = []
    guard !words.isEmpty else { return found }

    walkNames(root: root, skipped: skipped, ignored: ignored) { url, _ in
      if words.allSatisfy({ url.lastPathComponent.localizedStandardContains($0) }), (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true { found.append(url) }

      return found.count < limit
    }

    return found
  }
}
