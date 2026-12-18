import Foundation
import Observation
import SwiftUI

/// What Theseus does for an extension's context, implemented by the runner for each extension it loads.
@_spi(Host)
@MainActor
public protocol ExtensionHost: AnyObject, Sendable {
  func log(_ line: String)
  func write(_ name: String, _ data: Data, replacing expected: Data?) async throws
}

/// An extension's way to Theseus, one per extension, shared by its tabs in every window. Views read it as `@Environment(\.theseus)`.
@MainActor @Observable
public final class TheseusContext {
  @ObservationIgnored nonisolated private let host: (any ExtensionHost)?
  private struct Edit {
    var data: Data
    var expected: Data?
    var failure: String?
  }

  private var files: [String: Data] = [:]
  private var failures: [String: String] = [:]
  private var listingFailure: String?
  private var edits: [String: Edit] = [:]
  @ObservationIgnored private var revision = -1

  @_spi(Host) public var readFailures: [String] {
    if let listingFailure { return [listingFailure] }

    return failures.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }
  }

  @_spi(Host) public var unsaved: [String] { edits.keys.sorted() }

  @_spi(Host) public func saveFailure(for name: String) -> String? { edits[name]?.failure }

  @_spi(Host) public func retry(_ name: String) {
    guard let host, edits[name]?.failure != nil else { return }

    edits[name]?.failure = nil
    Task { await save(name, host: host) }
  }

  @_spi(Host) public func discard(_ name: String) {
    if edits[name]?.failure != nil { edits[name] = nil }
  }

  @_spi(Host) public init(host: any ExtensionHost) { self.host = host }

  /// The context of a view that the runner did not load, such as a preview, which does nothing.
  nonisolated init() { host = nil }

  nonisolated static let unloaded = TheseusContext()

  /// Adds a line to the extension's console, which Claude reads with read_console_messages. `print` goes to the runner's output,
  /// which nothing reads.
  public func log(_ line: String) { host?.log(line) }

  @_spi(Host) public func setFiles(_ files: [String: Data], failures: [String: String], listingFailure: String?, revision: Int) {
    guard revision > self.revision else { return }

    self.revision = revision
    if self.files != files { self.files = files }
    if self.failures != failures { self.failures = failures }
    if self.listingFailure != listingFailure { self.listingFailure = listingFailure }
  }

  func data(named name: String) -> Data? { edits[name]?.data ?? files[name] }

  func write(_ name: String, _ data: Data) {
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

extension EnvironmentValues {
  @Entry public var theseus = TheseusContext.unloaded
}

@_spi(Host)
extension TheseusExtension {
  /// The Viewer tabs `body` declares, in their order.
  public var viewerTabs: [ViewerTab] {
    let contribution: any Contribution = body

    return ((contribution as? ContributionGroup)?.parts ?? [contribution]).compactMap { $0 as? ViewerTab }
  }
}
