import AppKit
import Subprocess

/// How a line of a file differs from its last commit.
enum LineChange {
  case added, changed, deleted

  var color: NSColor {
    switch self {
    case .added: .systemGreen.withAlphaComponent(0.18)
    case .changed: .systemOrange.withAlphaComponent(0.18)
    case .deleted: .systemRed.withAlphaComponent(0.25)
    }
  }
}

/// The file's text at HEAD, empty for an untracked file, nil outside a repository or for an ignored file.
func committedText(of url: URL) async -> String? {
  let git = ["-C", url.deletingLastPathComponent().path]
  let name = url.lastPathComponent
  let shown = try? await run(.path("/usr/bin/git"), arguments: Arguments(git + ["--no-optional-locks", "show", "HEAD:./\(name)"]), output: .string(limit: 1 << 22), error: .discarded)

  if shown?.terminationStatus.isSuccess == true { return shown?.standardOutput ?? "" }

  let untracked = try? await run(.path("/usr/bin/git"), arguments: Arguments(git + ["ls-files", "--others", "--exclude-standard", "--", name]), output: .string(limit: 1 << 16), error: .discarded)
  guard untracked?.terminationStatus.isSuccess == true, !(untracked?.standardOutput ?? "").isEmpty else { return nil }

  return ""
}

/// Each changed line of `text` against `base`, as its UTF-16 range in `text`. A deletion marks the line that now follows it.
func lineChanges(of text: String, from base: String) -> [(range: NSRange, change: LineChange)] {
  let old = base.isEmpty ? [] : base.split(separator: "\n", omittingEmptySubsequences: false)
  let new = text.split(separator: "\n", omittingEmptySubsequences: false)
  var removed = Set<Int>()
  var inserted = Set<Int>()

  for step in new.difference(from: old) {
    switch step {
    case .remove(let offset, _, _): removed.insert(offset)
    case .insert(let offset, _, _): inserted.insert(offset)
    }
  }

  var changes: [Int: LineChange] = [:]
  var oldIndex = 0
  var newIndex = 0

  while oldIndex < old.count || newIndex < new.count {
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

    location += length + 1
  }

  return ranges
}
