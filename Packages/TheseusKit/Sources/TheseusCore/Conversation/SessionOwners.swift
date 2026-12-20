import ClaudeWorkspace
import Foundation

/// Reads which processes have sessions open whenever a registration or a transcript changes, or a registered process quits, since a
/// crashed process leaves its registration behind. A transcript no process registered for is picked up too.
@MainActor
public func followOwners(_ workspace: Workspace) async {
  let (changes, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
  var exits: [Int32: any DispatchSourceProcess] = [:]
  // The first read finds what is already running, such as the CLIs a crashed launch left behind.
  continuation.yield()

  await withDiscardingTaskGroup { group in
    for directory in [workspace.sessionsDirectory, workspace.projectsDirectory] {
      group.addTask {
        for await _ in treeChanges(in: directory.deletingLastPathComponent(), matching: directory) { continuation.yield() }
      }
    }

    for await _ in changes {
      let registrations = await SessionRegistration.read(in: workspace.sessionsDirectory)
      let (remaining, cutOff) = await OrphanRecovery.recover(registrations, launchesURL: workspace.launchesURL)
      await workspace.reconcileOwners(remaining, cutOff: cutOff)
      await workspace.discoverTranscripts()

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
