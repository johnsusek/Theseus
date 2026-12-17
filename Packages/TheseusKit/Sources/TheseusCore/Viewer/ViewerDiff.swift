import Foundation
import Subprocess

/// How a line of a file differs from its last commit.
public enum LineChange: Sendable {
  case added, changed, deleted
}

/// The file's text at HEAD, empty for an untracked file, nil outside a repository or for an ignored file.
public func committedText(of url: URL) async -> String? {
  let git = ["-C", url.deletingLastPathComponent().path]
  let name = url.lastPathComponent

  do {
    let shown = try await run(.path("/usr/bin/git"), arguments: Arguments(git + ["--no-optional-locks", "show", "HEAD:./\(name)"]), output: .string(limit: 1 << 22), error: .discarded)
    if shown.terminationStatus.isSuccess { return shown.standardOutput }

    let untracked = try await run(.path("/usr/bin/git"), arguments: Arguments(git + ["ls-files", "--others", "--exclude-standard", "--", name]), output: .string(limit: 1 << 16), error: .discarded)
    guard untracked.terminationStatus.isSuccess, !untracked.standardOutput.isEmpty else { return nil }

    return ""
  } catch {
    log.error("git could not read \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    return nil
  }
}

/// Each changed line of `text` against `base`, as its UTF-16 range in `text`. A deletion marks the line that now follows it.
public func lineChanges(of text: String, from base: String) -> [(range: NSRange, change: LineChange)] {
  let old = base.isEmpty ? [] : base.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
  let new = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
  let prefix = zip(old, new).prefix { $0 == $1 }.count
  let suffix = zip(old[prefix...].reversed(), new[prefix...].reversed()).prefix { $0 == $1 }.count
  let oldMiddle = old[prefix..<(old.count - suffix)]
  let newMiddle = new[prefix..<(new.count - suffix)]
  guard !Task.isCancelled else { return [] }

  var removed = Set<Int>()
  var inserted = Set<Int>()

  if oldMiddle.count + newMiddle.count <= 1024 {
    for step in newMiddle.difference(from: oldMiddle) {
      switch step {
      case .remove(let offset, _, _): removed.insert(offset + prefix)
      case .insert(let offset, _, _): inserted.insert(offset + prefix)
      }
    }
  } else {
    // Bound the cost of a large rewrite by marking its changed span as one edit.
    removed = Set(oldMiddle.indices)
    inserted = Set(newMiddle.indices)
  }

  var changes: [Int: LineChange] = [:]
  var oldIndex = prefix
  var newIndex = prefix

  while oldIndex < oldMiddle.endIndex || newIndex < newMiddle.endIndex {
    let removedStart = oldIndex
    let insertedStart = newIndex

    while oldIndex < old.count, removed.contains(oldIndex) { oldIndex += 1 }

    while newIndex < new.count, inserted.contains(newIndex) { newIndex += 1 }

    let wasRemoved = oldIndex > removedStart

    if newIndex > insertedStart {
      for line in insertedStart..<newIndex { changes[line] = wasRemoved ? .changed : .added }
    } else if wasRemoved, !new.isEmpty {
      changes[min(newIndex, new.count - 1)] = .deleted
    }

    if !wasRemoved, newIndex == insertedStart {
      oldIndex += 1
      newIndex += 1
    }
  }

  var location = 0
  var ranges: [(range: NSRange, change: LineChange)] = []

  for (index, line) in new.enumerated() {
    let length = line.utf16.count

    if let change = changes[index] { ranges.append((NSRange(location: location, length: length), change)) }

    location += length
    if line.endIndex < text.endIndex { location += text[line.endIndex].utf16.count }
  }

  return ranges
}
