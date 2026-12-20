import Foundation
import Observation
import SwiftUI

/// The data files in the `data` subfolder of an artifact's folder as the runner mirrors them. One per artifact, shared by its contexts in
/// every window. Edits go to Theseus, which checks and writes them.
@_spi(Host)
@MainActor @Observable
public final class ExtensionData {
  private struct Edit {
    var data: Data
    var expected: Data?
    var failure: String?
    var validate: (Data) throws -> Void
  }

  /// An edit not yet saved, which Theseus keeps so it outlives the runner's process.
  public struct Draft: Codable, Sendable {
    public var data: Data
    public var expected: Data?
  }

  public struct DecodeFailure: Identifiable {
    public let id = UUID()
    public let name: String
    public let message: String
    fileprivate var discarded = false
  }

  @ObservationIgnored nonisolated private let host: (any ExtensionHost)?
  private var files: [String: Data] = [:]
  private var failures: [String: String] = [:]
  private var listingFailure: String?
  private var edits: [String: Edit] = [:] {
    didSet { reportDrafts() }
  }
  @ObservationIgnored private var reportingDrafts = false
  @ObservationIgnored private var incompatible: [String: DecodeFailure] = [:]
  @ObservationIgnored private var pendingDecoded: [String: [ObjectIdentifier: Result<Any, Error>]] = [:]
  @ObservationIgnored private var decoded: [String: [ObjectIdentifier: Result<Any, Error>]] = [:]
  private var decodeFailureRevision = 0
  @ObservationIgnored private var revision = -1
  @ObservationIgnored private var fileRevisions: [String: Int] = [:]

  public init(host: any ExtensionHost) { self.host = host }

  nonisolated init() { host = nil }

  public var readFailures: [String] {
    if let listingFailure { return [listingFailure] }

    return failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
  }

  public var unsaved: [String] { edits.keys.sorted() }

  public var decodeFailures: [DecodeFailure] {
    _ = decodeFailureRevision
    return incompatible.values.filter { !$0.discarded }.sorted { $0.name < $1.name }
  }

  public func discardSavedData(_ failure: DecodeFailure) {
    guard incompatible[failure.name]?.id == failure.id else { return }

    incompatible[failure.name]?.discarded = true
    decodeFailureRevision += 1
  }

  public func saveFailure(for name: String) -> String? { edits[name]?.failure }

  public func retry(_ name: String) {
    guard let host, let edit = edits[name], edit.failure != nil, canReplace(name, validate: edit.validate) else { return }

    // The expected value stays the one the edit was made from, so Retry never replaces a change the user has not seen.
    edits[name]?.failure = nil
    Task { await save(name, host: host) }
  }

  public func discard(_ name: String) {
    guard edits[name]?.failure != nil else { return }

    edits[name] = nil
    pendingDecoded[name] = nil
  }

  public func resetDecoders() {
    decoded.removeAll()
    pendingDecoded.removeAll()

    if !incompatible.isEmpty {
      incompatible.removeAll()
      decodeFailureRevision += 1
    }
  }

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
  }

  public func setFile(_ name: String, data: Data?, failure: String?, revision: Int) {
    guard revision > max(self.revision, fileRevisions[name] ?? -1) else { return }

    fileRevisions[name] = revision

    if files[name] != data {
      files[name] = data

      invalidateDecoded(name)
    }

    if failures[name] != failure { failures[name] = failure }
  }

  /// The value in the file `name`, or `initial` when the file is missing or does not decode as `Value`.
  func value<Value: Codable>(_ name: String, initial: Value) -> Value {
    let edit = edits[name]
    guard let data = edit?.data ?? files[name] else { return initial }

    do {
      return try decode(Value.self, name: name, data: data, pending: edit != nil)
    } catch {
      if edit == nil {
        recordDecodeFailure(name, error)
      }

      return initial
    }
  }

  private func decode<Value: Decodable>(_ type: Value.Type, name: String, data: Data, pending: Bool = false) throws -> Value {
    let key = ObjectIdentifier(type)
    let cached = pending ? pendingDecoded[name]?[key] : decoded[name]?[key]
    if let cached {
      guard let value = try cached.get() as? Value else { throw CocoaError(.coderReadCorrupt) }

      return value
    }

    let result = Result { try JSONDecoder().decode(type, from: data) }.map { $0 as Any }

    if pending {
      pendingDecoded[name, default: [:]][key] = result

      if case .failure(let error) = result { host?.log("\(name) has an unsaved value that could not be decoded: \(error)") }
    } else {
      decoded[name, default: [:]][key] = result
    }

    guard let value = try result.get() as? Value else { throw CocoaError(.coderReadCorrupt) }

    return value
  }

  private func invalidateDecoded(_ name: String) {
    decoded[name] = nil
    if incompatible.removeValue(forKey: name) != nil { decodeFailureRevision += 1 }
  }

  func set<Value: Codable>(_ value: Value, _ name: String) {
    let validate: (Data) throws -> Void = { [weak self] data in _ = try self?.decode(Value.self, name: name, data: data) }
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

    pendingDecoded[name] = nil
    stage(data, name, validate: validate, host: host)
  }

  /// The text of the markdown file `name`, empty when the file is missing.
  func text(_ name: String) -> String {
    guard let data = edits[name]?.data ?? files[name] else { return "" }

    return String(decoding: data, as: UTF8.self)
  }

  func setText(_ text: String, _ name: String) {
    let validate: (Data) throws -> Void = { _ in }
    guard let host, canReplace(name, validate: validate) else { return }

    stage(Data(text.utf8), name, validate: validate, host: host)
  }

  private func stage(_ data: Data, _ name: String, validate: @escaping (Data) throws -> Void, host: any ExtensionHost) {
    if edits[name] != nil {
      edits[name]?.data = data
      edits[name]?.validate = validate
      return
    }

    edits[name] = Edit(data: data, expected: files[name], validate: validate)
    Task { await save(name, host: host) }
  }

  private func canReplace(_ name: String, validate: (Data) throws -> Void) -> Bool {
    guard listingFailure == nil, failures[name] == nil else { return false }
    if let failure = incompatible[name] { return failure.discarded }
    guard let saved = files[name] else { return true }

    do {
      try validate(saved)
      return true
    } catch {
      recordDecodeFailure(name, error)
      return false
    }
  }

  private func recordDecodeFailure(_ name: String, _ error: Error) {
    guard incompatible[name] == nil else { return }

    let message = String(describing: error)
    incompatible[name] = DecodeFailure(name: name, message: message)
    host?.log("\(name) could not be decoded: \(message)")

    // A getter can find the failure while SwiftUI is evaluating the artifact's body.
    Task { decodeFailureRevision += 1 }
  }

  /// Takes back the drafts Theseus kept from this artifact's previous process and saves them again, against the values they were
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

  private func save(_ name: String, host: any ExtensionHost) async {
    while let edit = edits[name] {
      do {
        try await host.write(name, edit.data, replacing: edit.expected)
      } catch {
        edits[name]?.failure = error.localizedDescription
        return
      }

      if edits[name]?.data == edit.data {
        edits[name] = nil
        pendingDecoded[name] = nil
        return
      }

      edits[name]?.expected = edit.data
    }
  }
}
