import Foundation
import Observation
import SwiftUI

/// A folder's JSON data files as the runner mirrors them: an extension's `data/`, or the files at the top of a native artifact's
/// folder. One per extension, shared by its contexts in every window. Edits go to Theseus, which checks and writes them.
@_spi(Host)
@MainActor @Observable
public final class ExtensionData {
  private struct Edit {
    var data: Data
    var expected: Data?
    var failure: String?
  }

  @ObservationIgnored nonisolated private let host: (any ExtensionHost)?
  private var files: [String: Data] = [:]
  private var failures: [String: String] = [:]
  private var listingFailure: String?
  private var edits: [String: Edit] = [:]
  @ObservationIgnored private var revision = -1

  public init(host: any ExtensionHost) { self.host = host }

  nonisolated init() { host = nil }

  public var readFailures: [String] {
    if let listingFailure { return [listingFailure] }

    return failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
  }

  public var unsaved: [String] { edits.keys.sorted() }

  public func saveFailure(for name: String) -> String? { edits[name]?.failure }

  public func retry(_ name: String) {
    guard let host, edits[name]?.failure != nil else { return }

    edits[name]?.failure = nil
    Task { await save(name, host: host) }
  }

  public func discard(_ name: String) {
    if edits[name]?.failure != nil { edits[name] = nil }
  }

  public func setFiles(_ files: [String: Data], failures: [String: String], listingFailure: String?, revision: Int) {
    guard revision > self.revision else { return }

    self.revision = revision
    if self.files != files { self.files = files }
    if self.failures != failures { self.failures = failures }
    if self.listingFailure != listingFailure { self.listingFailure = listingFailure }
  }

  /// The value in the file `name`, or `initial` when the file is missing or does not decode as `Value`.
  func value<Value: Codable>(_ name: String, initial: Value) -> Value {
    guard let data = edits[name]?.data ?? files[name] else { return initial }

    do {
      return try JSONDecoder().decode(Value.self, from: data)
    } catch {
      host?.log("\(name) does not decode as \(Value.self), so it reads as the initial value: \(error)")
      return initial
    }
  }

  func set<Value: Codable>(_ value: Value, _ name: String) {
    let encoder = JSONEncoder()
    let data: Data

    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]

    do {
      data = try encoder.encode(value)
    } catch {
      host?.log("\(name) not written: \(error)")
      return
    }

    guard let host, listingFailure == nil, failures[name] == nil else { return }

    if edits[name] != nil {
      edits[name]?.data = data
      return
    }

    edits[name] = Edit(data: data, expected: files[name])
    Task { await save(name, host: host) }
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
        return
      }

      edits[name]?.expected = edit.data
    }
  }
}

/// Codable values an extension keeps by key, each in `data/<key>.json` in its folder, which survive reloads and relaunches. A key is
/// letters, digits, `_` and `-`. A native artifact's keys are the JSON files at the top of its folder, as `@ArtifactFile` uses them.
///
/// ```swift
/// Button("Count") { theseus.storage["count", default: 0] += 1 }
/// Toggle("Compact", isOn: theseus.storage.binding("compact", default: false))
/// ```
@MainActor
public struct TheseusStorage {
  let data: ExtensionData

  public subscript<Value: Codable>(key: String, default initial: Value) -> Value {
    get { data.value(key + ".json", initial: initial) }
    nonmutating set { data.set(newValue, key + ".json") }
  }

  public func binding<Value: Codable>(_ key: String, default initial: Value) -> Binding<Value> {
    let data = data

    return Binding(get: { data.value(key + ".json", initial: initial) }, set: { data.set($0, key + ".json") })
  }
}
