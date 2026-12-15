import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// One hidden `claude` in an empty folder that answers `initialize`, `get_context_usage` and `mcp_status`, then stops. No turn is
/// sent, so it makes no API call. It is a bare `ClaudeSession` the workspace never sees, so it shows in no sidebar, badge or stat.
@MainActor
final class OrganizerProbe {
  private var task: Task<Void, Never>?

  /// Starts a run in `folder`, stopping one in flight. `update` gets the replies so far after each one, and once more when it stops.
  func run(in folder: URL, installation: ClaudeInstallation?, update: @escaping @MainActor (UserScope.Probe) -> Void) {
    task?.cancel()
    task = Task {
      var probe = UserScope.Probe()
      var options = SessionOptions(workingDirectory: folder)

      options.installation = installation
      options.includePartialMessages = false
      options.extraArguments = ["--no-session-persistence"]
      update(probe)

      let session = ClaudeSession(options: options)

      do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        probe.initialize = try await session.start()
        update(probe)
        probe.contextUsage = try await session.request("get_context_usage", ["detail": "summary"])
        update(probe)

        // Servers connect in the background; give up on a slow one after 30 seconds and keep what came back. claude.ai connectors
        // are fetched first, so the list starts out empty; an empty list counts as final only after 5 seconds.
        let start = ContinuousClock.now

        while true {
          probe.servers = try await session.request("mcp_status")["mcpServers"]
          update(probe)
          let servers = probe.servers?.array ?? []
          let waiting = servers.isEmpty ? ContinuousClock.now < start + .seconds(5) : servers.contains { $0["status"]?.string == "pending" }
          guard waiting, ContinuousClock.now < start + .seconds(30) else { break }

          try await Task.sleep(for: .seconds(servers.isEmpty ? 0.5 : 2))
        }

        // The MCP categories appear only once servers have connected.
        probe.contextUsage = try await session.request("get_context_usage", ["detail": "summary"])
      } catch is CancellationError {
        await session.close(timeout: .seconds(2))
        return
      } catch {
        guard !Task.isCancelled else {
          await session.close(timeout: .seconds(2))
          return
        }

        probe.failure = error.localizedDescription
      }

      probe.isFinished = true
      update(probe)
      await session.close()
    }
  }

  func stop() {
    task?.cancel()
    task = nil
  }
}
