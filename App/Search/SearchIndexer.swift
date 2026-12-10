@preconcurrency import CoreSpotlight
import ClaudeEngine
import ClaudeWorkspace
import Foundation
import Observation
import os

/// The custom attributes every item carries, which queries filter and fetch by. `text` is the item's text again, stored for snippets,
/// since Core Spotlight indexes `textContent` without keeping it.
enum SearchKey {
  static let project = key("theseusProject")
  /// The item's identifier, which a query cannot otherwise filter by.
  static let id = key("theseusId")
  static let text = key("theseusText", searchable: false)

  private static func key(_ name: String, searchable: Bool = true) -> CSCustomAttributeKey {
    guard let key = CSCustomAttributeKey(keyName: name, searchable: searchable, searchableByDefault: false, unique: false, multiValued: false) else { fatalError("Invalid attribute key \(name)") }

    return key
  }
}

/// A root session to index: what the main actor knows about it, so the transcript can be read anywhere.
struct SearchSource: Sendable {
  struct Agent: Sendable {
    var id: String
    var toolUseId: String
    var title: String
    var file: URL?
  }

  var id: String
  var file: URL
  var project: URL
  var projectName: String
  var title: String
  var updatedAt: Date
  /// Its subagents at every depth.
  var agents: [Agent]
  /// The session's domain: its project's folder under `~/.claude/projects`, then its id. Deleting the project's folder name as a domain
  /// removes every session in it.
  var domain: String { "\(file.deletingLastPathComponent().lastPathComponent).\(id)" }
}

/// How far the first pass over the transcripts has come, for the results popover.
@MainActor @Observable
final class SearchProgress {
  var done = 0
  var total = 0
  var isIndexing: Bool { done < total }
}

/// Keeps the Core Spotlight index in step with the transcripts on disk, artifacts and triggers. Each pass reads only the transcripts
/// that changed since the last one, newest first, and saves where it got to after every batch, so a quit mid-pass resumes there.
actor SearchIndexer {
  private struct Cursor: Codable {
    var version = SearchText.version
    /// Also the index's client state, so an index Spotlight reset or rebuilt is noticed.
    var generation = String(UUID().uuidString.prefix(8))
    /// Each indexed transcript's stamp and domain, by its path.
    var entries: [String: Entry] = [:]
    /// What the artifact and trigger items were last built from.
    var artifacts = ""
    var triggers = ""
  }

  private struct Entry: Codable {
    var stamp: String
    var domain: String
  }

  private let index = CSSearchableIndex(name: "Theseus")
  private let cursorURL: URL
  private var cursor: Cursor?
  private var pending: (sources: [SearchSource], triggers: [SearchNamed])?
  /// The artifacts last given, which a pass indexes again once Spotlight lost them.
  private var artifacts: [SearchNamed]?
  private var isRunning = false
  let progress: SearchProgress

  private let delegate = SearchIndexDelegate()

  init(directory: URL, progress: SearchProgress) {
    cursorURL = directory.appending(path: "search.json")
    self.progress = progress
    index.indexDelegate = delegate
  }

  /// Lets Spotlight's requests to index items again reach this indexer, which calls `onReindex` to run a pass for them.
  func setUp(onReindex: @escaping @Sendable () -> Void) {
    delegate.indexer = self
    delegate.onReindex = onReindex
  }

  /// Brings the index up to date with `sources` and `triggers`, and with `artifacts`, where nil keeps the last ones given. A call
  /// during a pass waits for it.
  func update(_ sources: [SearchSource], artifacts: [SearchNamed]?, triggers: [SearchNamed]) async {
    if let artifacts { self.artifacts = artifacts }

    pending = (sources, triggers)
    guard !isRunning else { return }

    isRunning = true
    defer { isRunning = false }

    while let next = pending {
      pending = nil

      do {
        try await pass(next.sources, triggers: next.triggers)
      } catch {
        log.error("Search stopped indexing: \(error.localizedDescription, privacy: .public)")
      }
    }
  }

  /// Forgets everything indexed. The new cursor's generation is not the index's, so the next pass empties the index and rebuilds it,
  /// and a pass under way ends at its next save. Spotlight asks for this when it lost the index.
  func reset() {
    cursor = Cursor()
    save()
  }

  /// Edits the cursor and saves it, unless it was reset since `generation` was read. False then, which ends the pass, so it marks
  /// nothing as indexed in an index about to be emptied.
  private func keep(_ generation: String, _ edit: (inout Cursor) -> Void) -> Bool {
    var current = loadCursor()
    guard current.generation == generation else { return false }

    edit(&current)
    cursor = current
    save()
    return true
  }

  /// Empties the index and tags it with a new generation.
  private func start() async throws -> Cursor {
    let fresh = Cursor()
    let state = Data(fresh.generation.utf8)
    cursor = fresh
    try await spotlight("emptying the index") { [index] in try? await index.deleteAllSearchableItems() }
    index.beginBatch()
    try await spotlight("tagging the index") { [index] in try await index.endBatch(withClientState: state) }
    save()
    return fresh
  }

  /// Forgets the sessions of the items Spotlight could not keep, so the next pass indexes them again.
  func forget(_ identifiers: [String]) {
    var current = loadCursor()
    let sessions = Set(identifiers.compactMap { identifier -> String? in
      if case .turn(let session, _, _) = SearchTarget(identifier: identifier) { session } else { nil }
    })

    current.entries = current.entries.filter { entry in !sessions.contains { entry.value.domain.hasSuffix(".\($0)") } }

    if identifiers.contains(where: { $0.hasPrefix("artifact/") }) { current.artifacts = "" }

    if identifiers.contains(where: { $0.hasPrefix("trigger/") }) { current.triggers = "" }

    cursor = current
    save()
  }

  /// Spotlight's reset and forget requests change the cursor while a pass waits on Spotlight, so the pass reads the cursor again after
  /// each wait and saves only its own changes to it.
  private func pass(_ sources: [SearchSource], triggers: [SearchNamed]) async throws {
    let state = try await spotlight("reading the index's state") { [index] in try? await index.fetchLastClientState() }
    var generation = loadCursor().generation

    if loadCursor().version != SearchText.version || state.map({ String(decoding: $0, as: UTF8.self) }) != generation {
      generation = try await start().generation
    }

    let listed = Set(sources.map(\.file.path))

    // A transcript gone from disk takes its items along; one not listed because its turn is running keeps them.
    let gone = loadCursor().entries.filter { !listed.contains($0.key) && !FileManager.default.fileExists(atPath: $0.key) }

    if !gone.isEmpty {
      let domains = gone.map(\.value.domain)
      try await spotlight("removing deleted conversations") { [index] in try? await index.deleteSearchableItems(withDomainIdentifiers: domains) }
      let removed = keep(generation) { cursor in
        for path in gone.keys { cursor.entries[path] = nil }
      }
      guard removed else { return }
    }

    if let artifacts, let built = try await replace(artifacts, domain: "artifacts", built: loadCursor().artifacts) {
      guard keep(generation, { $0.artifacts = built }) else { return }
    }

    if let built = try await replace(triggers, domain: "triggers", built: loadCursor().triggers) {
      guard keep(generation, { $0.triggers = built }) else { return }
    }

    let stamped = sources.map { ($0, stamp($0)) }
    let entries = loadCursor().entries
    let changed = stamped.filter { entries[$0.0.file.path]?.stamp != $0.1 }.sorted { $0.0.updatedAt > $1.0.updatedAt }
    let alreadyIndexed = stamped.count - changed.count

    await MainActor.run { [progress] in
      progress.total = stamped.count
      progress.done = alreadyIndexed
    }

    for batch in stride(from: 0, to: changed.count, by: 20).map({ Array(changed[$0..<min($0 + 20, changed.count)]) }) {
      var items: [CSSearchableItem] = []

      for (source, _) in batch { items += Self.items(for: source) }

      let domains = batch.map(\.0.domain)
      let state = Data(generation.utf8)
      try await spotlight("clearing \(batch.count) conversations") { [index] in try? await index.deleteSearchableItems(withDomainIdentifiers: domains) }
      index.beginBatch()
      index.indexSearchableItems(items, completionHandler: nil)
      try await spotlight("indexing \(batch.count) conversations") { [index] in try await index.endBatch(withClientState: state) }

      let indexed = keep(generation) { cursor in
        for (source, stamp) in batch { cursor.entries[source.file.path] = Entry(stamp: stamp, domain: source.domain) }
      }
      guard indexed else { return }

      await MainActor.run { [progress, count = batch.count] in progress.done += count }
    }
  }

  /// Replaces a domain's items when what they are built from is not `built`, and returns what they are built from now. Nil when
  /// nothing changed or the items could not be indexed.
  private func replace(_ named: [SearchNamed], domain: String, built: String) async throws -> String? {
    let signature = named.map { "\($0.target.identifier)\u{1}\($0.title)\u{1}\($0.text)" }.joined(separator: "\u{2}")
    guard signature != built else { return nil }

    let items = named.map { $0.item(domain: domain) }
    try await spotlight("clearing \(domain)") { [index] in try? await index.deleteSearchableItems(withDomainIdentifiers: [domain]) }

    do {
      try await spotlight("indexing \(domain)") { [index] in try await index.indexSearchableItems(items) }
      return signature
    } catch let stall as SearchStall {
      throw stall
    } catch {
      log.error("Search could not index \(domain, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// The sizes and dates of the session's transcript files and its title, which change whenever what it shows could.
  private func stamp(_ source: SearchSource) -> String {
    let files = [source.file] + source.agents.compactMap(\.file)
    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
    let stamps = files.map { file in
      let values = try? file.resourceValues(forKeys: keys)
      return "\(values?.fileSize ?? -1):\(values?.contentModificationDate?.timeIntervalSinceReferenceDate ?? 0)"
    }
    return ([source.title] + source.agents.map(\.title) + stamps).joined(separator: "|")
  }

  /// The session's turns and its subagents' turns as items, each turn in parts small enough for Spotlight.
  private static func items(for source: SearchSource) -> [CSSearchableItem] {
    let transcript: Transcript

    do {
      transcript = try Transcript(contentsOf: source.file)
    } catch {
      log.error("Search could not read \(source.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }

    let conversations = [(source.id, source.title, transcript)] + source.agents.compactMap { agent in
      transcript.agentTranscript(agent.toolUseId).map { (agent.id, agent.title, $0) }
    }

    return conversations.flatMap { session, title, transcript in
      SearchText.turns(of: transcript).flatMap { turn in
        SearchText.parts(turn.text).enumerated().map { part, text in
          let attributes = CSSearchableItemAttributeSet(contentType: .text)
          attributes.title = title
          attributes.contentDescription = String(turn.prompt.prefix(300))
          attributes.textContent = text
          attributes.containerTitle = source.projectName
          attributes.contentCreationDate = turn.date
          let identifier = SearchTarget.turn(session: session, turn: turn.turn, part: part).identifier
          attributes.setValue(source.project.path as NSString, forCustomKey: SearchKey.project)
          attributes.setValue(identifier as NSString, forCustomKey: SearchKey.id)
          attributes.setValue(text as NSString, forCustomKey: SearchKey.text)
          let item = CSSearchableItem(uniqueIdentifier: identifier, domainIdentifier: source.domain, attributeSet: attributes)
          item.expirationDate = .distantFuture
          return item
        }
      }
    }
  }

  private func loadCursor() -> Cursor {
    if let cursor { return cursor }

    let loaded = (try? JSONDecoder().decode(Cursor.self, from: Data(contentsOf: cursorURL))) ?? Cursor()
    cursor = loaded
    return loaded
  }

  private func save() {
    guard let cursor else { return }

    do {
      try JSONEncoder().encode(cursor).write(to: cursorURL, options: .atomic)
    } catch {
      log.error("Search could not save its cursor: \(error.localizedDescription, privacy: .public)")
    }
  }
}

/// A Core Spotlight call that did not return in time.
struct SearchStall: LocalizedError {
  var call: String
  var errorDescription: String? { "Core Spotlight did not finish \(call) within two minutes" }
}

/// Runs a Core Spotlight call, giving up on it after two minutes, because a call that never returns would otherwise hold back every
/// later pass until the app quits.
private func spotlight<T: Sendable>(_ call: String, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
  try await withCheckedThrowingContinuation { continuation in
    let waiting = OSAllocatedUnfairLock(initialState: Optional(continuation))
    let timer = Task {
      try await Task.sleep(for: .seconds(120))
      waiting.withLock { $0.take() }?.resume(throwing: SearchStall(call: call))
    }

    Task {
      let result: Result<T, Error>

      do {
        result = .success(try await body())
      } catch {
        result = .failure(error)
      }

      timer.cancel()
      waiting.withLock { $0.take() }?.resume(with: result)
    }
  }
}

/// An artifact or trigger as an index item: found by its name and text, and opened by its target.
struct SearchNamed: Sendable {
  var target: SearchTarget
  var project: URL
  var title: String
  var text: String

  func item(domain: String) -> CSSearchableItem {
    let attributes = CSSearchableItemAttributeSet(contentType: .text)
    attributes.title = title
    attributes.textContent = text
    attributes.contentDescription = String(text.prefix(300))
    attributes.containerTitle = project.lastPathComponent
    attributes.setValue(project.path as NSString, forCustomKey: SearchKey.project)
    attributes.setValue(target.identifier as NSString, forCustomKey: SearchKey.id)
    attributes.setValue(String(text.prefix(SearchText.partLimit)) as NSString, forCustomKey: SearchKey.text)
    let item = CSSearchableItem(uniqueIdentifier: target.identifier, domainIdentifier: domain, attributeSet: attributes)
    item.expirationDate = .distantFuture
    return item
  }
}

/// Hears Spotlight ask for items again: all of them when it lost the index, or some it could not keep.
final class SearchIndexDelegate: NSObject, CSSearchableIndexDelegate, @unchecked Sendable {
  weak var indexer: SearchIndexer?
  var onReindex: @Sendable () -> Void = {}

  func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void) {
    nonisolated(unsafe) let acknowledge = acknowledgementHandler

    Task { [indexer, onReindex] in
      await indexer?.reset()
      acknowledge()
      onReindex()
    }
  }

  func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexSearchableItemsWithIdentifiers identifiers: [String], acknowledgementHandler: @escaping () -> Void) {
    nonisolated(unsafe) let acknowledge = acknowledgementHandler

    Task { [indexer, onReindex] in
      await indexer?.forget(identifiers)
      acknowledge()
      onReindex()
    }
  }
}
