import Foundation
import Testing

/// Holds the latest scan of the official desktop app and CLI (scripts/official-scan) against what Theseus says it handles,
/// so a release that drops or renames something Theseus reads fails here before a user sees it.
struct OfficialSnapshotTests {
  struct Snapshot: Decodable {
    let desktop: String
    let cli: String
    let items: [String: [String]]
    let missingWording: [String: [String]]
  }

  struct Entry: Decodable {
    let status: String
    let importance: String
    let note: String
    let direction: String?
  }

  let snapshot: Snapshot
  let classification: [String: Entry]

  init() throws {
    let fixtures = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "Fixtures")
    snapshot = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: fixtures.appending(path: "official-snapshot.json")))
    classification = try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: fixtures.appending(path: "official-classification.json")))
  }

  /// Whether the scan found the item in the desktop app, the CLI or the Agent SDK, not only in local transcripts.
  func ships(_ item: String) -> Bool { snapshot.items[item]?.contains { ["cli", "desktop", "sdk"].contains($0) } == true }

  @Test func everyItemIsClassified() {
    for (item, sources) in snapshot.items.sorted(by: { $0.key < $1.key }) where classification[item] == nil {
      Issue.record("\(item) (found in \(sources.joined(separator: ", "))) is new in desktop app \(snapshot.desktop) or Claude Code \(snapshot.cli). Classify it in Tests/Fixtures/official-classification.json as handled, ignored or pinned.")
    }
  }

  @Test func handledItemsStillShip() {
    for (item, entry) in classification.sorted(by: { $0.key < $1.key }) where entry.status == "handled" && !ships(item) {
      Issue.record("\(item) is handled by Theseus but desktop app \(snapshot.desktop) and Claude Code \(snapshot.cli) no longer have it. Find what replaced it, update Theseus, then reclassify it.")
    }
  }

  @Test func pinnedWordingStillShips() {
    for (item, entry) in classification.sorted(by: { $0.key < $1.key }) where entry.status == "pinned" && !ships(item) {
      let missing = snapshot.missingWording[item]?.map { "\"\($0)\"" }.joined(separator: ", ") ?? "the whole matcher"
      Issue.record("\(item): desktop app \(snapshot.desktop) or Claude Code \(snapshot.cli) no longer has \(missing). Update the matcher in ClaudeEngine's EnglishMarkers.swift and its test, then rescan.")
    }
  }

  @Test func classificationIsWellFormed() {
    for (item, entry) in classification.sorted(by: { $0.key < $1.key }) {
      #expect(["handled", "ignored", "pinned"].contains(entry.status), "\(item): status \(entry.status)")
      #expect(["common", "occasional", "niche"].contains(entry.importance), "\(item): importance \(entry.importance)")
      #expect(!entry.note.isEmpty && !entry.note.contains("\n"), "\(item): the note must be one line")
      #expect((entry.status == "pinned") == item.hasPrefix("sentence:"), "\(item): only sentences are pinned, and every sentence is")
      #expect([nil, "toCLI", "toHost"].contains(entry.direction) && (entry.direction == nil || item.hasPrefix("control:")), "\(item): direction \(entry.direction ?? "")")
    }
  }
}
