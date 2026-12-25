@preconcurrency import CoreSpotlight
import ClaudeWorkspace
import Foundation
import Observation
import os
import TheseusStorage

/// The custom attributes every item carries, which queries filter and fetch by. `text` is the item's text again, stored for snippets,
/// since Core Spotlight indexes `textContent` without keeping it.
public enum SearchKey {
  /// The path of the project the item belongs to.
  public static let project = key("theseusProject")
  /// The item's identifier, which a query cannot otherwise filter by.
  public static let id = key("theseusId")
  /// The item's text, kept for snippets and not searched.
  public static let text = key("theseusText", searchable: false)

  private static func key(_ name: String, searchable: Bool = true) -> CSCustomAttributeKey {
    guard let key = CSCustomAttributeKey(keyName: name, searchable: searchable, searchableByDefault: false, unique: false, multiValued: false) else { fatalError("Invalid attribute key \(name)") }

    return key
  }
}

/// A root session to index: what the main actor knows about it, so the transcript can be read anywhere.
public struct SearchSource: Sendable {
  /// A subagent of the session.
  public struct Agent: Sendable {
    public var id: String
    /// The Agent tool call that started it.
    public var toolUseId: String
    public var title: String
    /// Its own transcript file, which the indexer stamps to notice changes.
    public var file: URL?

    public init(id: String, toolUseId: String, title: String, file: URL? = nil) {
      self.id = id
      self.toolUseId = toolUseId
      self.title = title
      self.file = file
    }
  }

  public var id: String
  /// The session's transcript.
  public var file: URL
  /// The project folder.
  public var project: URL
  public var projectName: String
  public var title: String
  public var updatedAt: Date
  /// Its subagents at every depth.
  public var agents: [Agent]

  public init(id: String, file: URL, project: URL, projectName: String, title: String, updatedAt: Date, agents: [Agent]) {
    self.id = id
    self.file = file
    self.project = project
    self.projectName = projectName
    self.title = title
    self.updatedAt = updatedAt
    self.agents = agents
  }
}

/// How far the first pass over the transcripts has come, for the results popover.
@MainActor @Observable
public final class SearchProgress {
  /// Transcripts the pass has indexed or found up to date.
  public var done = 0
  /// Transcripts in the pass.
  public var total = 0
  /// Whether a pass is under way.
  public var isIndexing: Bool { done < total }

  public init() {}
}

/// Keeps the Core Spotlight index in step with the transcripts on disk, library items and triggers. Each pass reads only the transcripts
/// that changed since the last one, newest first, submits only the turns whose hash changed, and saves where it got to after every
/// batch, so a quit mid-pass resumes there. Items are replaced in place by identifier and only the ones a build no longer has are removed, because removing by domain can take
/// corespotlightd minutes.
public actor SearchIndexer {
  private struct Cursor: Codable {
    var version = SearchText.version
    /// Also the index's client state, so an index Spotlight reset or rebuilt is noticed.
    var generation = String(UUID().uuidString.prefix(8))
    var checkpoint: UUID?
    /// Each indexed transcript's stamp and conversations, by its path.
    var entries: [String: Entry] = [:]
    var libraryItems = Built()
    var triggers = Built()
  }

  private struct Entry: Codable, Equatable {
    var stamp: String
    var metadata: SearchMetadata
    var layout: SearchTranscriptLayout
    /// By session: the transcript's session and each of its subagents.
    var conversations: [String: SearchIndexed] = [:]
    var identifiers: [String] { conversations.flatMap { $0.value.identifiers(session: $0.key) } }

    func hasContent(_ stamp: FileStamp, layout: SearchTranscriptLayout) -> Bool { self.layout == layout && self.stamp == stamp.value }
  }

  /// Items written together, and the transcripts they complete.
  private struct Batch {
    let revision: Int
    var items: [CSSearchableItem] = []
    var removing: [String] = []
    var entries: [String: Entry] = [:]
    /// Transcripts with a slice Spotlight refused, which keep the items they had.
    var refused: Set<String> = []
  }

  private struct FileStamp {
    let value: String
    let bytes: Int?
  }

  /// A write holds at most this many items, or 20 transcripts, whichever comes first.
  private static let batchItems = 500

  /// What the library item or trigger items were last built from, and their identifiers.
  private struct Built: Codable {
    var signature = ""
    var ids: [String] = []
  }

  private let index = CSSearchableIndex(name: "Theseus")
  private let cursorFile: StoreFile<Cursor>
  private let journal: SearchCursorJournal<Entry>
  private var cursor: Cursor?
  private var needsCheckpoint = false
  private var history = SearchHistoryCache()
  private let transcriptsDirectory: URL
  private var fileMetadata: SearchFileMetadata
  private var watcher: Task<Void, Never>?
  private var revision = 0
  private var pending: (sources: [SearchSource], libraryItems: [SearchNamed]?, triggers: [SearchNamed]?)?
  private var isRunning = false
  /// The last index batch written, which can outlast its call when Core Spotlight stalls.
  private var lastBatch: Task<Result<Void, any Error>, Never>?
  /// How far the current pass has come.
  public let progress: SearchProgress

  private let delegate = SearchIndexDelegate()

  /// Keeps its cursor in `directory` and reads transcripts from `transcriptsDirectory`.
  public init(directory: URL, transcriptsDirectory: URL, progress: SearchProgress) {
    cursorFile = StoreFile(directory.appending(path: "search.json"), format: .compactJSON)
    journal = SearchCursorJournal(file: directory.appending(path: "search-batches.jsonl"))
    self.transcriptsDirectory = transcriptsDirectory
    fileMetadata = SearchFileMetadata(directory: transcriptsDirectory)
    self.progress = progress
    index.indexDelegate = delegate
  }

  /// Lets Spotlight's requests to index items again reach this indexer, which calls `onReindex` to run a pass for them.
  public func setUp(onReindex: @escaping @Sendable () -> Void) {
    delegate.indexer = self
    delegate.onReindex = onReindex
    watcher?.cancel()
    fileMetadata.update(.unavailable)
    watcher = Task { [weak self, transcriptsDirectory] in
      for await change in treeFileChanges(in: transcriptsDirectory) {
        guard !Task.isCancelled, let self else { return }

        if case .paths(let files, let subtrees) = change, subtrees.isEmpty, !files.contains(where: { $0.hasSuffix(".jsonl") }) { continue }

        await transcriptFilesChanged(change)
        onReindex()
      }
    }
  }

  deinit { watcher?.cancel() }

  private func transcriptFilesChanged(_ change: TreeFileChange) { fileMetadata.update(change) }

  /// Brings the index up to date. Nil leaves a discovery result alone while its first scan is pending.
  public func update(_ sources: [SearchSource], libraryItems: [SearchNamed]?, triggers: [SearchNamed]?) async {
    pending = (sources, libraryItems, triggers)
    guard !isRunning else { return }

    isRunning = true
    defer { isRunning = false }

    while let next = pending {
      pending = nil

      do {
        try await pass(next.sources, libraryItems: next.libraryItems, triggers: next.triggers)
      } catch {
        log.error("Search stopped indexing: \(error.localizedDescription, privacy: .public)")
      }

      // A pass that stopped early is no longer indexing, whatever it had left.
      await MainActor.run { [progress] in progress.done = progress.total }
    }
  }

  /// Forgets everything indexed. The new cursor's generation is not the index's, so the next pass empties the index and rebuilds it,
  /// and a pass under way ends at its next save. Spotlight asks for this when it lost the index.
  public func reset() {
    revision += 1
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
    cursor = fresh
    try await spotlight("emptying the index") { [index] in try await index.deleteAllSearchableItems() }
    try await write([], removing: [], generation: fresh.generation, call: "tagging the index")
    save()
    return fresh
  }

  /// Marks what built the items Spotlight could not keep as changed, so the next pass indexes them again.
  public func forget(_ identifiers: [String]) {
    revision += 1
    var current = loadCursor()
    let lost = Set(identifiers)

    for (path, entry) in current.entries {
      var edited = entry

      for (session, indexed) in entry.conversations {
        if lost.contains(SearchTarget.conversation(session: session).identifier) { edited.conversations[session]?.hash = "" }

        for (turn, kept) in indexed.turns where (0..<kept.parts).contains(where: { lost.contains(SearchTarget.turn(session: session, turn: turn, part: $0).identifier) }) {
          edited.conversations[session]?.turns[turn] = nil
        }
      }

      guard edited != entry else { continue }

      edited.stamp = ""
      current.entries[path] = edited
    }

    if current.libraryItems.ids.contains(where: lost.contains) { current.libraryItems.signature = "" }

    if current.triggers.ids.contains(where: lost.contains) { current.triggers.signature = "" }

    cursor = current
    save()
  }

  /// Spotlight's reset and forget requests change the cursor while a pass waits on Spotlight, so the pass reads the cursor again after
  /// each wait and saves only its own changes to it.
  private func pass(_ sources: [SearchSource], libraryItems: [SearchNamed]?, triggers: [SearchNamed]?) async throws {
    let revision = self.revision
    // A state that cannot be read ends the pass. Only one that reads as another generation, as a new or emptied index's does, starts over.
    let state = String(decoding: try await spotlight("reading the index's state") { [index] in try await index.fetchLastClientState() }, as: UTF8.self)
    var generation = loadCursor().generation

    if state != generation {
      generation = try await start().generation
    } else if loadCursor().version != SearchText.version {
      // Every transcript is read again, and only turns whose text changed are submitted.
      let cleared = keep(generation) { cursor in
        cursor.version = SearchText.version
        for path in cursor.entries.keys { cursor.entries[path]?.stamp = "" }
      }
      guard cleared else { return }
    }

    let listed = Set(sources.map(\.file.path))

    // A transcript gone from disk takes its items along; one not listed because its turn is running keeps them.
    let gone = loadCursor().entries.filter { !listed.contains($0.key) && fileMetadata.stat(URL(filePath: $0.key)) == .missing }

    if !gone.isEmpty {
      try await write([], removing: gone.values.flatMap(\.identifiers), generation: generation, call: "removing \(gone.count) deleted conversations")
      let removed = keep(generation) { cursor in
        for path in gone.keys { cursor.entries[path] = nil }
      }
      guard removed else { return }
    }

    if let libraryItems, let built = try await replace(libraryItems, kind: "libraryItems", built: loadCursor().libraryItems, generation: generation) {
      guard keep(generation, { $0.libraryItems = built }) else { return }
    }

    if let triggers, let built = try await replace(triggers, kind: "triggers", built: loadCursor().triggers, generation: generation) {
      guard keep(generation, { $0.triggers = built }) else { return }
    }

    let entries = loadCursor().entries
    let stamped = sources.map { source in (source: source, stamp: stamp(source), metadata: SearchMetadata(source), layout: SearchTranscriptLayout(source)) }
    let changed = stamped.filter { source, stamp, metadata, layout in
      guard let previous = entries[source.file.path] else { return true }

      return previous.metadata != metadata || !previous.hasContent(stamp, layout: layout)
    }.sorted { $0.source.updatedAt > $1.source.updatedAt }
    let alreadyIndexed = stamped.count - changed.count
    history.retain(stamped.compactMap { source, stamp, _, _ in
      stamp.bytes.map { SearchHistoryCache.Candidate(file: source.file, updatedAt: source.updatedAt, bytes: $0) }
    }, listed: listed)

    await MainActor.run { [progress] in
      progress.total = stamped.count
      progress.done = alreadyIndexed
    }

    var batch = Batch(revision: revision)

    for (source, stamp, metadata, layout) in changed {
      guard revision == self.revision else { return }

      let path = source.file.path
      let previous = entries[path]
      var entry = Entry(stamp: stamp.value, metadata: metadata, layout: layout, conversations: previous?.conversations ?? [:])
      var items: [CSSearchableItem] = []

      if previous?.hasContent(stamp, layout: layout) != true {
        guard let conversations = conversations(for: source) else { continue }

        let changes = SearchChanges(previous: entry.conversations, conversations: conversations)
        items = changes.submit.map { Self.item($0, source: source) }
        batch.removing += changes.removing
        entry.conversations = changes.indexed
      }

      let submitted = Set(items.map(\.uniqueIdentifier))
      items += metadata.updates(from: previous?.metadata, indexed: entry.conversations, excluding: submitted).map { identifier, title in
        Self.metadataItem(identifier: identifier, title: title, metadata: metadata)
      }

      // Large conversations complete only after their last slice is written.
      var remaining = items[...]

      while batch.items.count + remaining.count > Self.batchItems {
        let room = Self.batchItems - batch.items.count
        batch.items += remaining.prefix(room)
        remaining = remaining.dropFirst(room)
        guard try await flush(&batch, generation: generation, open: path) else { return }
      }

      batch.items += remaining
      batch.entries[path] = entry

      if batch.items.count >= Self.batchItems || batch.entries.count >= 20 {
        guard try await flush(&batch, generation: generation, open: nil) else { return }
      }
    }

    if !batch.entries.isEmpty {
      guard try await flush(&batch, generation: generation, open: nil) else { return }
    }
  }

  /// Writes `batch` and saves the transcripts it completes, then empties it. `open` is a transcript the batch holds only some of the
  /// items of. False when the cursor was reset meanwhile, which ends the pass.
  private func flush(_ batch: inout Batch, generation: String, open: String?) async throws -> Bool {
    guard batch.revision == revision else { return false }

    if !batch.items.isEmpty || !batch.removing.isEmpty {
      do {
        try await write(batch.items, removing: batch.removing, generation: generation, call: "indexing \(batch.items.count) items")
      } catch let error as CSIndexError where error.code == .invalidItemError {
        // Retain the cursor entries for this batch so the next pass can retry the write.
        let paths = (Array(batch.entries.keys) + [open].compactMap { $0 }).joined(separator: ", ")
        log.error("Search could not index \(paths, privacy: .public): \(error.localizedDescription, privacy: .public)")
        batch.refused.formUnion(batch.entries.keys)

        if let open { batch.refused.insert(open) }
      }
    }

    let entries = batch.entries
    let refused = batch.refused
    guard batch.revision == revision, keepBatch(generation, entries: entries, refused: refused) else { return false }

    batch = Batch(revision: batch.revision, refused: refused.subtracting(entries.keys))
    await MainActor.run { [progress, count = entries.count] in progress.done += count }
    return true
  }

  private func keepBatch(_ generation: String, entries: [String: Entry], refused: Set<String>) -> Bool {
    var current = loadCursor()
    guard current.generation == generation else { return false }
    guard !entries.isEmpty else { return true }

    let updates = entries.filter { !refused.contains($0.key) }
    guard !updates.isEmpty else { return true }

    current.entries.merge(updates) { _, latest in latest }
    cursor = current

    if let checkpoint = current.checkpoint, !needsCheckpoint {
      do {
        if try journal.append(updates, after: checkpoint) >= 1_048_576 { save() }
      } catch {
        log.error("Search could not save its cursor batch: \(error.localizedDescription, privacy: .public)")
        save()
      }
    } else {
      save()
    }

    return true
  }

  /// Replaces the library item or trigger items when what they are built from is not `built`, and returns what they are built from now.
  /// Nil when nothing changed or the items could not be indexed.
  private func replace(_ named: [SearchNamed], kind: String, built: Built, generation: String) async throws -> Built? {
    let signature = named.map { "\($0.target.identifier)\u{1}\($0.project.path)\u{1}\($0.title)\u{1}\($0.text)" }.joined(separator: "\u{2}")
    guard signature != built.signature else { return nil }

    let items = named.map(\.item)
    let ids = items.map(\.uniqueIdentifier)
    let kept = Set(ids)

    do {
      try await write(items, removing: built.ids.filter { !kept.contains($0) }, generation: generation, call: "indexing \(kind)")
      return Built(signature: signature, ids: ids)
    } catch let stall as SearchStall {
      throw stall
    } catch {
      log.error("Search could not index \(kind, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }

  /// Indexes `items` and removes the items with the `stale` identifiers in one batch, which tags the index with `generation`.
  /// Throws what Spotlight refused to take, which the batch's end does not report.
  private func write(_ items: [CSSearchableItem], removing stale: [String], generation: String, call: String) async throws {
    let state = Data(generation.utf8)
    // A batch that timed out may still be open, so this one begins only after it ends.
    let previous = lastBatch
    let body: @Sendable () async -> Result<Void, any Error> = { [index] in
      _ = await previous?.value
      var refusal: (any Error)?
      index.beginBatch()

      do {
        if !stale.isEmpty { try await index.deleteSearchableItems(withIdentifiers: stale) }

        if !items.isEmpty { try await index.indexSearchableItems(items) }
      } catch {
        refusal = error
      }

      // The batch ends even after a refusal, because the next one cannot begin until it has.
      do {
        try await index.endBatch(withClientState: state)
      } catch {
        return .failure(error)
      }

      return refusal.map { .failure($0) } ?? .success(())
    }
    let batch = Task { await body() }
    lastBatch = batch
    try await spotlight(call) { try await batch.value.get() }
  }

  /// Stamps file content independently of indexed titles and project names.
  private func stamp(_ source: SearchSource) -> FileStamp {
    let files = [source.file] + source.agents.compactMap(\.file)
    let tooLarge = SearchHistoryCache.byteLimit + 1
    var bytes: Int? = 0
    let stamps = files.map { file -> String in
      switch fileMetadata.stat(file) {
      case .present(let metadata):
        bytes = bytes.map { min(tooLarge, $0 + min(metadata.size, tooLarge)) }
        return metadata.stamp
      case .missing:
        bytes = nil
        return "missing"
      case .unreadable:
        bytes = nil
        return "unreadable"
      }
    }
    return FileStamp(value: stamps.joined(separator: "|"), bytes: bytes)
  }

  /// The session and its subagents with their turns. Nil when its transcript cannot be read.
  private func conversations(for source: SearchSource) -> [SearchConversation]? {
    let transcript: Transcript

    do {
      transcript = try history.read(source.file)
    } catch {
      log.error("Search could not read \(source.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }

    let agents = source.agents.compactMap { agent in transcript.agentTranscript(agent.toolUseId).map { SearchConversation(session: agent.id, title: agent.title, turns: SearchText.turns(of: $0)) } }
    return [SearchConversation(session: source.id, title: source.title, turns: SearchText.turns(of: transcript))] + agents
  }

  private static func item(_ text: SearchItemText, source: SearchSource) -> CSSearchableItem {
    let attributes = CSSearchableItemAttributeSet(contentType: .text)
    attributes.title = text.title
    attributes.contentDescription = text.prompt
    attributes.textContent = text.text
    attributes.containerTitle = source.projectName
    attributes.contentCreationDate = text.date
    attributes.setValue(source.project.path as NSString, forCustomKey: SearchKey.project)
    attributes.setValue(text.target.identifier as NSString, forCustomKey: SearchKey.id)

    if let body = text.text { attributes.setValue(body as NSString, forCustomKey: SearchKey.text) }

    let item = CSSearchableItem(uniqueIdentifier: text.target.identifier, domainIdentifier: nil, attributeSet: attributes)
    item.expirationDate = .distantFuture
    return item
  }

  private static func metadataItem(identifier: String, title: String, metadata: SearchMetadata) -> CSSearchableItem {
    let attributes = CSSearchableItemAttributeSet(contentType: .text)
    attributes.title = title
    attributes.containerTitle = metadata.projectName
    attributes.setValue(metadata.project as NSString, forCustomKey: SearchKey.project)
    let item = CSSearchableItem(uniqueIdentifier: identifier, domainIdentifier: nil, attributeSet: attributes)
    item.isUpdate = true
    item.expirationDate = .distantFuture
    return item
  }

  private func loadCursor() -> Cursor {
    if let cursor { return cursor }

    var loaded: Cursor

    do {
      loaded = try cursorFile.read() ?? Cursor()
    } catch {
      // The cursor only records what the index holds, so an unreadable one starts over and the next save replaces it.
      log.error("Search cursor not read \(self.cursorFile.url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      loaded = Cursor()
    }

    if let checkpoint = loaded.checkpoint {
      loaded.entries.merge(journal.entries(after: checkpoint)) { _, latest in latest }
    }

    cursor = loaded
    return loaded
  }

  private func save() {
    guard var saved = cursor else { return }

    saved.checkpoint = UUID()

    do {
      try cursorFile.write(saved)
      cursor = saved
      needsCheckpoint = false
      journal.clear()
    } catch {
      needsCheckpoint = true
      log.error("Search could not save its cursor: \(error.localizedDescription, privacy: .public)")
    }
  }
}

/// A Core Spotlight call that did not return in time.
public struct SearchStall: LocalizedError {
  /// What the call was doing, such as "emptying the index".
  public var call: String
  public var errorDescription: String? { "Core Spotlight did not finish \(call) within two minutes" }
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

/// A library item or trigger as an index item: found by its name and text, and opened by its target.
public struct SearchNamed: Sendable {
  /// What opening the result shows.
  public var target: SearchTarget
  /// The project folder.
  public var project: URL
  public var title: String
  /// The text the item is found by.
  public var text: String

  /// The item to index.
  public var item: CSSearchableItem {
    let attributes = CSSearchableItemAttributeSet(contentType: .text)
    attributes.title = title
    attributes.textContent = text
    attributes.contentDescription = String(text.prefix(300))
    attributes.containerTitle = project.lastPathComponent
    attributes.setValue(project.path as NSString, forCustomKey: SearchKey.project)
    attributes.setValue(target.identifier as NSString, forCustomKey: SearchKey.id)
    attributes.setValue(String(text.prefix(SearchText.partLimit)) as NSString, forCustomKey: SearchKey.text)
    let item = CSSearchableItem(uniqueIdentifier: target.identifier, domainIdentifier: nil, attributeSet: attributes)
    item.expirationDate = .distantFuture
    return item
  }

  public init(target: SearchTarget, project: URL, title: String, text: String) {
    self.target = target
    self.project = project
    self.title = title
    self.text = text
  }
}

/// Hears Spotlight ask for items again: all of them when it lost the index, or some it could not keep.
public final class SearchIndexDelegate: NSObject, CSSearchableIndexDelegate, @unchecked Sendable {
  /// The indexer that handles the requests.
  public weak var indexer: SearchIndexer?
  /// Runs after each request is handled, to start a pass.
  public var onReindex: @Sendable () -> Void = {}

  /// Resets the indexer so the next pass rebuilds the whole index.
  public func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexAllSearchableItemsWithAcknowledgementHandler acknowledgementHandler: @escaping () -> Void) {
    nonisolated(unsafe) let acknowledge = acknowledgementHandler

    Task { [indexer, onReindex] in
      await indexer?.reset()
      acknowledge()
      onReindex()
    }
  }

  /// Makes the indexer index the items with `identifiers` again on its next pass.
  public func searchableIndex(_ searchableIndex: CSSearchableIndex, reindexSearchableItemsWithIdentifiers identifiers: [String], acknowledgementHandler: @escaping () -> Void) {
    nonisolated(unsafe) let acknowledge = acknowledgementHandler

    Task { [indexer, onReindex] in
      await indexer?.forget(identifiers)
      acknowledge()
      onReindex()
    }
  }
}
