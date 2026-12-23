import Foundation

/// A JSON document's bytes, which `ClaudeJSONFile` edits by splicing text at byte offsets. It walks only the objects an edit's path goes
/// through and skips every other value whole. It expects text JSONSerialization has accepted, with an object at the top.
struct JSONText {
  /// An object's member: where its key starts and ends, and its value's bytes.
  struct Member {
    let key: String
    let keyStart: Int
    let keyEnd: Int
    let value: Range<Int>
  }

  private static let quote = UInt8(ascii: "\"")
  private static let backslash = UInt8(ascii: "\\")
  private static let newline = UInt8(ascii: "\n")

  var bytes: [UInt8]

  static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D }

  private func byte(_ index: Int) -> UInt8 { bytes.indices.contains(index) ? bytes[index] : 0 }

  private func skipSpace(_ index: Int) -> Int {
    var index = index

    while index < bytes.count, Self.isSpace(bytes[index]) { index += 1 }

    return index
  }

  /// The offset just past the string starting at `index`.
  private func end(ofStringAt index: Int) -> Int {
    var index = index + 1

    while index < bytes.count, bytes[index] != Self.quote { index += bytes[index] == Self.backslash ? 2 : 1 }

    return index + 1
  }

  /// The offset just past the value starting at `index`.
  private func end(ofValueAt index: Int) -> Int {
    switch byte(index) {
    case Self.quote:
      return end(ofStringAt: index)
    case UInt8(ascii: "{"), UInt8(ascii: "["):
      var depth = 0
      var cursor = index

      while cursor < bytes.count {
        switch bytes[cursor] {
        case Self.quote:
          cursor = end(ofStringAt: cursor)
          continue
        case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
        case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
        default: break
        }

        cursor += 1

        if depth == 0 { return cursor }
      }

      return cursor
    default:
      var cursor = index

      while cursor < bytes.count, !Self.isSpace(bytes[cursor]), ![UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]")].contains(bytes[cursor]) { cursor += 1 }

      return cursor
    }
  }

  /// The string a JSON string token holds, quotes and escapes taken off.
  private func string(_ range: Range<Int>) -> String? {
    let inner = bytes[(range.lowerBound + 1)..<(range.upperBound - 1)]
    guard inner.contains(Self.backslash) else { return String(decoding: inner, as: UTF8.self) }

    do {
      return try JSONSerialization.jsonObject(with: Data(bytes[range]), options: .fragmentsAllowed) as? String
    } catch {
      log.error("JSON string not decoded: \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// The members of the object whose `{` is at `start`, and the offset of its `}`.
  private func members(ofObjectAt start: Int) -> (members: [Member], close: Int) {
    var members: [Member] = []
    var cursor = skipSpace(start + 1)

    while byte(cursor) == Self.quote {
      let keyEnd = end(ofStringAt: cursor)
      let valueStart = skipSpace(skipSpace(keyEnd) + 1)
      let valueEnd = end(ofValueAt: valueStart)
      members.append(Member(key: string(cursor..<keyEnd) ?? "", keyStart: cursor, keyEnd: keyEnd, value: valueStart..<valueEnd))
      cursor = skipSpace(valueEnd)

      if byte(cursor) == UInt8(ascii: ",") { cursor = skipSpace(cursor + 1) }
    }

    return (members, cursor)
  }

  /// The elements of the array whose `[` is at `start`, and the offset of its `]`.
  private func elements(ofArrayAt start: Int) -> (elements: [Range<Int>], close: Int) {
    var elements: [Range<Int>] = []
    var cursor = skipSpace(start + 1)

    while cursor < bytes.count, bytes[cursor] != UInt8(ascii: "]") {
      let end = end(ofValueAt: cursor)
      elements.append(cursor..<end)
      cursor = skipSpace(end)

      if byte(cursor) == UInt8(ascii: ",") { cursor = skipSpace(cursor + 1) }
    }

    return (elements, cursor)
  }

  /// The offset where the line holding `index` starts.
  private func lineStart(of index: Int) -> Int {
    var start = index

    while start > 0, bytes[start - 1] != Self.newline { start -= 1 }

    return start
  }

  /// The spaces and tabs that start the line holding `index`.
  private func indent(ofLineAt index: Int) -> String {
    let start = lineStart(of: index)
    var end = start

    while end < bytes.count, bytes[end] == 0x20 || bytes[end] == 0x09 { end += 1 }

    return String(decoding: bytes[start..<end], as: UTF8.self)
  }

  /// One level of the file's indentation: the first indented line's, else two spaces.
  private var indentUnit: String {
    guard let newline = bytes.firstIndex(of: Self.newline) else { return "  " }

    let unit = indent(ofLineAt: newline + 1)
    return unit.isEmpty ? "  " : unit
  }

  /// What sits between a key and its value in the file, from the top-level object's first member; else `": "`.
  private var colon: String {
    guard let first = members(ofObjectAt: skipSpace(0)).members.first else { return ": " }

    return String(decoding: bytes[first.keyEnd..<first.value.lowerBound], as: UTF8.self)
  }

  private static func encoded(_ string: String) -> String {
    do {
      return String(decoding: try JSONSerialization.data(withJSONObject: string, options: [.fragmentsAllowed, .withoutEscapingSlashes]), as: UTF8.self)
    } catch {
      log.error("JSON string not encoded: \(error.localizedDescription, privacy: .public)")
      return "\"\""
    }
  }

  private mutating func replace(_ range: Range<Int>, with text: String) { bytes.replaceSubrange(range, with: Array(text.utf8)) }

  // MARK: Edits

  /// Walks the edit's path through the objects that exist, then changes the value at its end or creates the rest of the path.
  mutating func apply(_ edit: ClaudeJSONFile.Edit, file: URL) throws {
    let path = edit.path
    var object = skipSpace(0)

    for (depth, key) in path.enumerated() {
      let found = members(ofObjectAt: object)
      guard let member = found.members.last(where: { $0.key == key }) else { return insert(edit, keys: path[depth...], into: object, found) }

      if depth == path.count - 1, case .delete = edit { return try delete(key, from: object, found, edit: edit, file: file) }

      if depth == path.count - 1 { return try change(member.value, by: edit, file: file, key: key) }

      guard byte(member.value.lowerBound) == UInt8(ascii: "{") else { throw ClaudeJSONFile.Failure.mismatch(file, key: key) }

      object = member.value.lowerBound
    }
  }

  /// Sets the value, or adds to or takes from the array, at `value`.
  private mutating func change(_ value: Range<Int>, by edit: ClaudeJSONFile.Edit, file: URL, key: String) throws {
    if case .set(_, let isOn) = edit { return replace(value, with: isOn ? "true" : "false") }

    guard byte(value.lowerBound) == UInt8(ascii: "[") else { throw ClaudeJSONFile.Failure.mismatch(file, key: key) }

    let (elements, close) = elements(ofArrayAt: value.lowerBound)
    let target: String? = switch edit {
    case .insert(let string, _), .remove(let string, _): string
    case .set, .delete: nil
    }
    let match = elements.firstIndex { byte($0.lowerBound) == Self.quote && string($0) == target }

    switch edit {
    case .set, .delete:
      return
    case .insert(let string, _):
      guard match == nil else { return }
      guard let last = elements.last else { return replace((value.lowerBound + 1)..<close, with: Self.encoded(string)) }

      // A second element shows the file's separator; a lone one shows whether the array breaks lines.
      if elements.count > 1 {
        let separator = String(decoding: bytes[elements[elements.count - 2].upperBound..<last.lowerBound], as: UTF8.self)
        return replace(last.upperBound..<last.upperBound, with: separator + Self.encoded(string))
      }

      let breaks = bytes[(value.lowerBound + 1)..<last.lowerBound].contains(Self.newline)
      replace(last.upperBound..<last.upperBound, with: (breaks ? ",\n" + indent(ofLineAt: last.lowerBound) : ", ") + Self.encoded(string))
    case .remove:
      guard let index = match else { return }

      if elements.count == 1 {
        replace((value.lowerBound + 1)..<close, with: "")
      } else if index < elements.count - 1 {
        replace(elements[index].lowerBound..<elements[index + 1].lowerBound, with: "")
      } else {
        replace(elements[index - 1].upperBound..<elements[index].upperBound, with: "")
      }

      // Removes later copies too, from the text as it now reads.
      try change(value.lowerBound..<end(ofValueAt: value.lowerBound), by: edit, file: file, key: key)
    }
  }

  /// Takes the last member named `key` out of the object at `object`, with the separator after it, or before it for the last member,
  /// then the earlier copies from the text as it now reads.
  private mutating func delete(_ key: String, from object: Int, _ found: (members: [Member], close: Int), edit: ClaudeJSONFile.Edit, file: URL) throws {
    let members = found.members
    guard let index = members.lastIndex(where: { $0.key == key }) else { return }

    if members.count == 1 {
      replace((object + 1)..<found.close, with: "")
    } else if index < members.count - 1 {
      replace(members[index].keyStart..<members[index + 1].keyStart, with: "")
    } else {
      replace(members[index - 1].value.upperBound..<members[index].value.upperBound, with: "")
    }

    try apply(edit, file: file)
  }

  /// Adds the member for `keys`, the part of the path the object at `object` lacks, after its last member, indented as its members
  /// are, or on a line of its own in an empty object.
  private mutating func insert(_ edit: ClaudeJSONFile.Edit, keys: ArraySlice<String>, into object: Int, _ found: (members: [Member], close: Int)) {
    let leaf: String

    switch edit {
    case .set(_, let isOn): leaf = isOn ? "true" : "false"
    case .insert(let string, _): leaf = "[\(Self.encoded(string))]"
    case .remove, .delete: return
    }

    let unit = indentUnit
    let colon = colon

    guard let last = found.members.last else {
      let outer = indent(ofLineAt: object)
      let text = Self.member(keys, leaf: leaf, indent: outer + unit, unit: unit, colon: colon)
      return replace((object + 1)..<found.close, with: "\n" + outer + unit + text + "\n" + outer)
    }

    // A member that starts its line sets the indent; an object on one line stays on one line.
    let lead = indent(ofLineAt: last.keyStart)
    let startsLine = lineStart(of: last.keyStart) + lead.utf8.count == last.keyStart
    let text = Self.member(keys, leaf: leaf, indent: startsLine ? lead : nil, unit: unit, colon: colon)
    replace(last.value.upperBound..<last.value.upperBound, with: (startsLine ? ",\n" + lead : ", ") + text)
  }

  /// `"key": value` for the first of `keys`, with an object for each further key around `leaf`. `indent` is the member's line's
  /// indent, which its nested members add a `unit` to; nil keeps the member on one line.
  private static func member(_ keys: ArraySlice<String>, leaf: String, indent: String?, unit: String, colon: String) -> String {
    guard let key = keys.first else { return leaf }

    let rest = keys.dropFirst()
    guard !rest.isEmpty else { return encoded(key) + colon + leaf }

    let inner = member(rest, leaf: leaf, indent: indent.map { $0 + unit }, unit: unit, colon: colon)
    guard let indent else { return encoded(key) + colon + "{" + inner + "}" }

    return encoded(key) + colon + "{\n" + indent + unit + inner + "\n" + indent + "}"
  }
}
