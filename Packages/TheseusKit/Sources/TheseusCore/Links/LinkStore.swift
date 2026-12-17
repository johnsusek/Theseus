import Foundation

/// Each project's pinned files, artifacts, triggers, servers and tasks, in the order pinned, in `pins.json` beside the workspace's records.
/// Pins are shared by every window on the project. Conversation pins stay on the session records.
@MainActor
public final class LinkStore {
  /// Posted when a project's pins change, for its lists and start pages to show them.
  public static let pinsChanged = Notification.Name("LinkPinsChanged")
  private let file: URL
  private var pins: [String: [ItemLink]] = [:]

  public init(directory: URL) {
    file = directory.appending(path: "pins.json")
    guard FileManager.default.fileExists(atPath: file.path) else { return }

    do {
      pins = try JSONDecoder().decode([String: [ItemLink]].self, from: Data(contentsOf: file))
    } catch {
      log.error("Could not read the pins at \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
    }
  }

  /// A project's pins in order, a file-backed one at where its thing is now. One whose thing is missing is left out but kept, so it
  /// lists again when the thing comes back.
  public func pins(in project: URL) -> [ItemLink] {
    let key = project.standardizedFileURL.path
    var links = pins[key] ?? []
    var present: [ItemLink] = []
    var moved = false

    for index in links.indices {
      let (path, updated) = links[index].locate()

      // A move onto a path that is pinned already keeps the two apart.
      if let updated, !links.indices.contains(where: { $0 != index && links[$0].id == updated.id }) {
        links[index] = updated
        moved = true
      }

      if path != nil { present.append(links[index]) }
    }

    // A move found while reading is saved quietly; the lists reading it already show the new place.
    if moved {
      pins[key] = links

      do {
        try save(pins)
      } catch {
        log.error("Could not save the pins to \(self.file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }
    }

    return present
  }

  public func isPinned(_ link: ItemLink) -> Bool { pins[link.project]?.contains { $0.id == link.id } == true }

  /// Pins every link, or unpins them all when each is pinned already. The change is kept only once it is saved.
  public func togglePin(_ links: [ItemLink]) throws {
    guard !links.isEmpty else { return }

    let pinning = !links.allSatisfy(isPinned)
    var proposed = pins

    for link in links {
      var listed = proposed[link.project] ?? []

      if pinning, !listed.contains(where: { $0.id == link.id }) { listed.append(link) }

      if !pinning { listed.removeAll { $0.id == link.id } }

      proposed[link.project] = listed.isEmpty ? nil : listed
    }

    try save(proposed)
    pins = proposed
    NotificationCenter.default.post(name: Self.pinsChanged, object: self)
  }

  private func save(_ proposed: [String: [ItemLink]]) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try encoder.encode(proposed).write(to: file, options: .atomic)
  }
}
