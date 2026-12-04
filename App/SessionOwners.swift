import ClaudeWorkspace
import Foundation

/// Reads which processes have sessions open whenever a registration or a transcript changes, or a registered process quits, since a
/// crashed process leaves its registration behind.
@MainActor
func followOwners(_ workspace: Workspace) async {
  let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
  var exits: [Int32: any DispatchSourceProcess] = [:]

  await withDiscardingTaskGroup { group in
    for directory in [workspace.sessionsDirectory, workspace.projectsDirectory] {
      group.addTask {
        for await _ in treeChanges(in: directory.deletingLastPathComponent(), matching: directory) { continuation.yield() }
      }
    }

    for await _ in changes {
      do {
        try await workspace.readOwners()
      } catch {
        log.error("Could not save that a subagent finished: \(error.localizedDescription)")
      }

      let pids = Set(workspace.projects.flatMap(\.sessions).compactMap(\.owner?.pid))

      for pid in Set(exits.keys).subtracting(pids) { exits.removeValue(forKey: pid)?.cancel() }

      for pid in pids where exits[pid] == nil {
        let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        exit.setEventHandler { continuation.yield() }
        exit.resume()
        exits[pid] = exit
      }
    }
  }
}
