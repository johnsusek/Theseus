import Foundation
import Observation

/// Which control definitions the user allowed, by `Control.approvalHash` per project path. Kept outside the project,
/// so a cloned or pulled controls file cannot carry approvals of its own.
@MainActor
@Observable
final class ControlApprovals {
  private let file: URL
  private var hashes: [String: Set<String>]

  init(file: URL) {
    self.file = file

    guard let data = try? Data(contentsOf: file) else {
      hashes = [:]
      return
    }

    do {
      hashes = try JSONDecoder().decode([String: Set<String>].self, from: data)
    } catch {
      log.error("Could not read control approvals at \(file.path), so every control needs approval again: \(error.localizedDescription)")
      hashes = [:]
    }
  }

  func isApproved(_ control: Control, in project: URL) -> Bool { hashes[project.standardizedFileURL.path]?.contains(control.approvalHash) == true }

  func approve(_ control: Control, in project: URL) {
    hashes[project.standardizedFileURL.path, default: []].insert(control.approvalHash)

    do {
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
      try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(hashes).write(to: file, options: .atomic)
    } catch {
      log.error("Could not save control approvals at \(self.file.path): \(error.localizedDescription)")
    }
  }
}
