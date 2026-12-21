import Foundation
import Testing
@testable import TheseusCore

/// Whether the group is gone within `limit`: a killed leader stays a zombie until the runner reaps it.
func groupEnds(_ group: pid_t, limit: Duration = .seconds(5)) async throws -> Bool {
  let deadline = ContinuousClock.now + limit

  while kill(-group, 0) == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }

  return kill(-group, 0) != 0
}

// Nested in the serialized server suite, so its timings never overlap the servers those tests start.
extension PreviewServerTests {
  @MainActor
  struct ProcessLedgerTests {
    private struct Leftover: Encodable {
      var owner: ProcessMark
      var groups: [ProcessMark]
    }

    private let scratch = FileManager.default.temporaryDirectory.appending(path: "ProcessLedgerTests-\(UUID().uuidString)")
    private var records: URL { scratch.appending(path: "records") }

    /// Starts each script as a group logged in the scratch folder, runs `body` with their ids, then stops the groups, waits for
    /// them to end and removes the scratch folder, whether or not `body` throws.
    private func withGroups(_ scripts: [String], _ body: ([pid_t]) async throws -> Void) async throws {
      try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

      var groups: [pid_t] = []
      let outcome: Result<Void, any Error>

      do {
        for (index, script) in scripts.enumerated() { groups.append(try await startLogged(script, in: scratch, log: scratch.appending(path: "\(index).log")) { _ in }) }

        try await body(groups)
        outcome = .success(())
      } catch {
        outcome = .failure(error)
      }

      await stopProcessGroups(groups, grace: .milliseconds(100))

      for group in groups { #expect(try await groupEnds(group)) }

      try FileManager.default.removeItem(at: scratch)
      try outcome.get()
    }

    private func recordedGroups() throws -> [pid_t] {
      let json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: records.appending(path: "\(getpid()).json"))) as? [String: Any])
      return try #require(json["groups"] as? [[String: Any]]).compactMap { $0["id"] as? pid_t }
    }

    @Test func stoppingAGroupKillsWhatIgnoresTheSignal() async throws {
      // An ignored signal stays ignored across exec, so the shell and both sleeps shrug off SIGTERM.
      try await withGroups(["trap '' TERM; sleep 60 & sleep 60", "sleep 60 & sleep 60"]) { groups async throws in
        let (stubborn, polite) = (groups[0], groups[1])

        #expect(getpgid(stubborn) == stubborn && getpgid(polite) == polite)

        let mark = try #require(ProcessMark(stubborn))
        #expect(mark.isAlive && mark.groupIsAlive)
        var older = mark
        older.started -= 1
        #expect(!older.isAlive)

        let clock = ContinuousClock()
        let politeTime = await clock.measure { await stopProcessGroups([polite], grace: .seconds(5)) }
        #expect(politeTime < .seconds(2))
        #expect(try await groupEnds(polite))

        await stopProcessGroups([stubborn], grace: .milliseconds(300))
        #expect(try await groupEnds(stubborn))
        #expect(!mark.groupIsAlive)
      }
    }

    @Test func recordsEachGroupUntilQuitStopsIt() async throws {
      try await withGroups(["sleep 60"]) { groups async throws in
        let ledger = ProcessLedger(records: records)
        let record = records.appending(path: "\(getpid()).json")

        ledger.save()
        #expect(!FileManager.default.fileExists(atPath: record.path))

        ledger.add(groups[0])
        #expect(try recordedGroups() == groups)

        await ledger.stopEveryGroup(grace: .milliseconds(500))
        #expect(try await groupEnds(groups[0]))
        #expect(!FileManager.default.fileExists(atPath: record.path))
      }
    }

    @Test func theRecordGoesOnceItsGroupsEnd() async throws {
      try await withGroups(["sleep 60"]) { groups async throws in
        let ledger = ProcessLedger(records: records)

        ledger.add(groups[0])
        await stopProcessGroups(groups, grace: .milliseconds(500))
        #expect(try await groupEnds(groups[0]))

        ledger.save()
        #expect(!FileManager.default.fileExists(atPath: records.appending(path: "\(getpid()).json").path))
      }
    }

    @Test func takesOnlyTheRecordsOfGoneRuns() async throws {
      try await withGroups(["sleep 60", "sleep 60"]) { groups async throws in
        let (mine, left) = (groups[0], groups[1])
        let ledger = ProcessLedger(records: records)

        ledger.add(mine)

        // Its owner's start time no longer matches, as when that run is gone and a new process has its id.
        var gone = try #require(ProcessMark(getpid()))
        gone.started -= 1
        try JSONEncoder().encode(Leftover(owner: gone, groups: [try #require(ProcessMark(left))])).write(to: records.appending(path: "1.json"))
        try Data("not json".utf8).write(to: records.appending(path: "2.json"))

        #expect(ledger.takeLeftovers() == [left])
        #expect(try FileManager.default.contentsOfDirectory(atPath: records.path) == ["\(getpid()).json"])
        #expect(try recordedGroups() == [mine])
      }
    }
  }
}
