import Foundation
import Observation
#if SWIFT_PACKAGE
import TheseusCore
#endif

/// The data files in the `data` subfolder of an applet's folder as the runner mirrors them: those directly in it and the records of its
/// collections. One per applet, shared by its contexts in every window. Edits go to Theseus, which checks and writes them.
@_spi(Host)
@MainActor @Observable
public final class AppletData {
  struct Edit {
    /// Nil for a record being removed.
    var data: Data?
    var expected: Data?
    var failure: String?
    var validate: (Data) throws -> Void
  }

  /// An edit not yet saved, which Theseus keeps so it outlives the runner's process.
  public struct Draft: Codable, Sendable {
    public var data: Data?
    public var expected: Data?
  }

  /// A file's bytes with what they decoded to, as a type.
  struct DecodedFile {
    let data: Data
    let result: Result<Any, Error>
  }

  /// A data file that does not decode as the type a view reads it as, with the decoder's message.
  public struct DecodeFailure: Identifiable {
    public let id = UUID()
    public let name: String
    public let message: String
    fileprivate var discarded = false
  }

  @ObservationIgnored nonisolated let host: (any AppletHost)?
  private(set) var files: [String: Data] = [:] {
    didSet { changes += 1 }
  }
  private(set) var failures: [String: String] = [:]
  private var listingFailure: String?
  private(set) var edits: [String: Edit] = [:] {
    didSet {
      changes += 1
      reportDrafts()
    }
  }
  @ObservationIgnored private var reportingDrafts = false
  @ObservationIgnored private var incompatible: [String: DecodeFailure] = [:]
  /// The last decode of each file by type, kept with the bytes it decoded, so it is reused only while those bytes are the file's.
  @ObservationIgnored private var decoded: [String: [ObjectIdentifier: DecodedFile]] = [:]
  private var decodeFailureRevision = 0
  @ObservationIgnored private var revision = -1
  @ObservationIgnored private var fileRevisions: [String: Int] = [:]
  /// Counts every change to the files and edits, so a collection's sorted records are made again only after one.
  @ObservationIgnored private(set) var changes = 0
  /// Each collection a view has read, by name, with what the kit learned of its record type.
  @ObservationIgnored var collections: [String: RecordCollection] = [:]
  /// Collection names a view read that cannot be one, each logged once.
  @ObservationIgnored var refusedCollections: Set<String> = []
  /// Queries a view read that cannot run, by collection and reason, each logged once.
  @ObservationIgnored var refusedQueries: Set<String> = []
  /// The time in an id made last, so the next one sorts after it.
  @ObservationIgnored var lastIdTime = 0
  /// Each collection's report as the console last showed it, and the pending check for a new one.
  @ObservationIgnored var loggedReports: [String: AppletLoadReport.Collection] = [:]
  @ObservationIgnored var reportCheck: Task<Void, Never>?

  /// Makes the data of an applet whose edits go to `host`.
  public init(host: any AppletHost) { self.host = host }

  nonisolated init() { host = nil }

  /// The files that could not be read, each as `name: reason`, or only the failure to list the folder.
  public var readFailures: [String] {
    if let listingFailure { return [listingFailure] }

    return failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
  }

  /// The names of the files with edits not yet saved.
  public var unsaved: [String] { edits.keys.sorted() }

  /// The data files that do not decode, leaving out those the user chose to discard.
  public var decodeFailures: [DecodeFailure] {
    _ = decodeFailureRevision
    return incompatible.values.filter { !$0.discarded }.sorted { $0.name < $1.name }
  }

  /// Lets the next value set replace a file that does not decode, once the user chooses to discard what it holds.
  public func discardSavedData(_ failure: DecodeFailure) {
    guard incompatible[failure.name]?.id == failure.id else { return }

    incompatible[failure.name]?.discarded = true
    decodeFailureRevision += 1
  }

  /// Why the last save of `name` failed, nil when it did not.
  public func saveFailure(for name: String) -> String? { edits[name]?.failure }

  /// Saves a failed edit of `name` again.
  public func retry(_ name: String) {
    guard let host, let edit = edits[name], edit.failure != nil, canReplace(name, validate: edit.validate) else { return }

    // The expected value stays the one the edit was made from, so Retry never replaces a change the user has not seen.
    edits[name]?.failure = nil
    Task { await save(name, host: host) }
  }

  /// Drops a failed edit of `name`, so views read the file as saved.
  public func discard(_ name: String) {
    guard edits[name]?.failure != nil else { return }

    edits[name] = nil
  }

  /// Forgets what the previous build decoded, record types included, as a new build loads.
  public func resetDecoders() {
    decoded.removeAll()
    collections.removeAll()
    refusedCollections.removeAll()
    refusedQueries.removeAll()
    loggedReports.removeAll()

    if !incompatible.isEmpty {
      incompatible.removeAll()
      decodeFailureRevision += 1
    }
  }

  /// Takes every data file's bytes and read failure at `revision`, ignoring a snapshot older than the last one taken.
  public func setFiles(_ files: [String: Data], failures: [String: String], listingFailure: String?, revision: Int) {
    guard revision > self.revision else { return }

    self.revision = revision
    fileRevisions = fileRevisions.filter { $0.value > revision }
    var currentFiles = files
    var currentFailures = failures

    for name in fileRevisions.keys {
      currentFiles[name] = self.files[name]
      currentFailures[name] = self.failures[name]
    }

    if self.files != currentFiles {
      for name in Set(decoded.keys).union(incompatible.keys) where self.files[name] != currentFiles[name] {
        invalidateDecoded(name)
      }

      self.files = currentFiles
    }
    if self.failures != currentFailures { self.failures = currentFailures }
    if self.listingFailure != listingFailure { self.listingFailure = listingFailure }

    checkReports()
  }

  /// Takes the files that changed since the snapshot: each name's bytes, nil for a file that is gone, and its read failure.
  public func setFileChanges(_ changed: [String: Data?], failures: [String: String], listingFailure: String?, revision: Int) {
    for (name, data) in changed where revision > max(self.revision, fileRevisions[name] ?? -1) {
      fileRevisions[name] = revision

      if files[name] != data {
        files[name] = data
        invalidateDecoded(name)
      }

      if self.failures[name] != failures[name] { self.failures[name] = failures[name] }
    }

    if revision > self.revision, self.listingFailure != listingFailure { self.listingFailure = listingFailure }

    checkReports()
  }

  /// The bytes the file `name` holds with any unsaved edit, nil for a file that is missing or being removed.
  func current(_ name: String) -> Data? {
    if let edit = edits[name] { return edit.data }

    return files[name]
  }

  /// The value in the file `name`, or `initial` when the file is missing or does not decode as `Value`.
  func value<Value: Codable>(_ name: String, initial: Value) -> Value {
    let pending = edits[name] != nil
    guard let data = current(name) else { return initial }

    do {
      return try decode(Value.self, name: name, data: data, pending: pending) { try JSONDecoder().decode(Value.self, from: data) }
    } catch {
      if !pending {
        recordDecodeFailure(name, error)
      }

      return initial
    }
  }

  /// The value `make` decodes from `data`, the bytes of the file `name`. The last decode of each type is reused only while the bytes are
  /// unchanged, so a stale value cannot stick when a view reads the file while an edit is being staged.
  func decode<Value>(_ type: Value.Type, name: String, data: Data, pending: Bool = false, make: () throws -> Value) throws -> Value {
    let key = ObjectIdentifier(type)

    if let cached = decoded[name]?[key], cached.data == data {
      guard let value = try cached.result.get() as? Value else { throw CocoaError(.coderReadCorrupt) }

      return value
    }

    let result = Result { try make() }.map { $0 as Any }

    decoded[name, default: [:]][key] = DecodedFile(data: data, result: result)

    if pending, case .failure(let error) = result { host?.log("\(name) has an unsaved value that could not be decoded: \(error)") }

    guard let value = try result.get() as? Value else { throw CocoaError(.coderReadCorrupt) }

    return value
  }

  private func invalidateDecoded(_ name: String) {
    decoded[name] = nil
    if incompatible.removeValue(forKey: name) != nil { decodeFailureRevision += 1 }
  }

  func set<Value: Codable>(_ value: Value, _ name: String) {
    let validate: (Data) throws -> Void = { [weak self] data in _ = try self?.decode(Value.self, name: name, data: data) { try JSONDecoder().decode(Value.self, from: data) } }
    guard let host, canReplace(name, validate: validate) else { return }

    let encoder = JSONEncoder()
    let data: Data

    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    do {
      data = try encoder.encode(value)
    } catch {
      host.log("\(name) not written: \(error)")
      return
    }

    stage(data, name, validate: validate, host: host)
  }

  /// The text of the markdown file `name`, empty when the file is missing.
  func text(_ name: String) -> String {
    guard let data = current(name) else { return "" }

    return String(decoding: data, as: UTF8.self)
  }

  func setText(_ text: String, _ name: String) {
    let validate: (Data) throws -> Void = { _ in }
    guard let host, canReplace(name, validate: validate) else { return }

    stage(Data(text.utf8), name, validate: validate, host: host)
  }

  /// Keeps `data` as the file's unsaved value, nil to remove a record, and saves it unless a save is already running.
  func stage(_ data: Data?, _ name: String, validate: @escaping (Data) throws -> Void, host: any AppletHost) {
    if edits[name] != nil {
      edits[name]?.data = data
      edits[name]?.validate = validate
      return
    }

    edits[name] = Edit(data: data, expected: files[name], validate: validate)
    Task { await save(name, host: host) }
  }

  /// Whether the file can take a new value: it reads, and what it holds on disk passes `validate`. A data file that fails is offered
  /// to the user to discard; a record that fails is never replaced.
  func canReplace(_ name: String, validate: (Data) throws -> Void) -> Bool {
    guard listingFailure == nil, failures[name] == nil else { return false }
    if let failure = incompatible[name] { return failure.discarded }
    guard let saved = files[name] else { return true }

    do {
      try validate(saved)
      return true
    } catch {
      if name.contains("/") {
        host?.log("\(name) does not decode, so it is left as it is: \(RecordCoding.reason(error))")
      } else {
        recordDecodeFailure(name, error)
      }

      return false
    }
  }

  private func recordDecodeFailure(_ name: String, _ error: Error) {
    guard incompatible[name] == nil else { return }

    let message = String(describing: error)
    incompatible[name] = DecodeFailure(name: name, message: message)
    host?.log("\(name) could not be decoded: \(message)")

    // A getter can find the failure while SwiftUI is evaluating the applet's body.
    Task { decodeFailureRevision += 1 }
  }

  /// Takes back the drafts Theseus kept from this applet's previous process and saves them again, against the values they were
  /// made from.
  public func restore(_ encoded: Data) throws {
    guard let host else { return }

    for (name, draft) in try JSONDecoder().decode([String: Draft].self, from: encoded) where edits[name] == nil {
      edits[name] = Edit(data: draft.data, expected: draft.expected, validate: { _ in })
      Task { await save(name, host: host) }
    }
  }

  /// Hands Theseus the unsaved edits at most five times a second; an empty message means none are left.
  private func reportDrafts() {
    guard let host, !reportingDrafts else { return }

    reportingDrafts = true
    Task {
      do {
        try await Task.sleep(for: .milliseconds(200))
      } catch {}

      reportingDrafts = false

      do {
        let drafts = edits.mapValues { Draft(data: $0.data, expected: $0.expected) }
        host.keepDrafts(drafts.isEmpty ? Data() : try JSONEncoder().encode(drafts))
      } catch {
        host.log("Unsaved edits could not be handed to Theseus: \(error)")
      }
    }
  }

  private func save(_ name: String, host: any AppletHost) async {
    while let edit = edits[name] {
      do {
        if let data = edit.data {
          try await host.write(name, data, replacing: edit.expected)
        } else {
          try await host.remove(name, replacing: edit.expected)
        }
      } catch {
        edits[name]?.failure = error.localizedDescription
        return
      }

      if edits[name]?.data == edit.data {
        // Theseus sends the file's change later, so reads take the saved bytes from here until it does.
        if files[name] != edit.data {
          files[name] = edit.data
          invalidateDecoded(name)
        }

        edits[name] = nil
        return
      }

      edits[name]?.expected = edit.data
    }
  }
}
