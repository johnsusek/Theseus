import Foundation
import Synchronization
import Testing
@testable import TheseusApp
import TheseusCore

/// What a RunnerHost hands its runtime, the replies it sends and how often it stops the process.
private final class Record: Sendable {
  let replies = Mutex<[String?]>([])
  let calls = Mutex(0)
  let overloads = Mutex(0)

  var replyCount: Int { replies.withLock { $0.count } }
  var callCount: Int { calls.withLock { $0 } }
  var overloadCount: Int { overloads.withLock { $0 } }

  func reply(_ data: Data?, _ failure: String?) { replies.withLock { $0.append(failure) } }

  func called() { calls.withLock { $0 += 1 } }
}

@MainActor
@Suite struct RunnerHostTests {
  private func host(_ record: Record, current: Bool = true) -> RunnerHost {
    let calls = RunnerHostCalls(
      log: { _, _ in record.called() },
      write: { _, _, _, _ in
        record.called()
        return (Data("{}".utf8), nil)
      },
      keepDrafts: { _, _ in record.called() },
      request: { _, _, _ in
        record.called()
        return Data("null".utf8)
      },
      connected: { _ in },
      exited: { _ in }
    )

    return RunnerHost(slot: 1, host: calls, current: { current }, overloaded: { record.overloads.withLock { $0 += 1 } })
  }

  /// Lets the main-actor tasks the host started run.
  private func settle() async throws { try await Task.sleep(for: .milliseconds(100)) }

  private func message(_ call: some RunnerMessage) throws -> Data { try call.message() }

  @Test func everyRefusedSendIsAnsweredOnce() async throws {
    let file = ArtifactRoutes.fileLimit
    let refused = [
      Data("not a call".utf8),
      Data(count: RunnerHost.messageLimit + 1),
      try message(HostPost.log("sent the wrong way")),
      try message(HostCall.write(name: String(repeating: "n", count: 256), data: Data(), expected: nil)),
      try message(HostCall.write(name: "a", data: Data(count: file + 1), expected: nil)),
      try message(HostCall.write(name: "a", data: Data(), expected: Data(count: file + 1))),
      try message(HostCall.remove(name: String(repeating: "n", count: 256), expected: nil)),
      try message(HostCall.request(window: String(repeating: "w", count: 65), request: Data())),
      try message(HostCall.request(window: "w", request: Data(count: (1 << 20) + 1))),
    ]

    for data in refused {
      let record = Record()
      let runnerHost = host(record)

      runnerHost.send(data) { record.reply($0, $1) }
      try await settle()

      #expect(record.replyCount == 1)
      #expect(record.callCount == 0)
    }
  }

  @Test func refusedPostsReachNothing() async throws {
    let refused = [
      Data("not a post".utf8),
      Data(count: RunnerHost.messageLimit + 1),
      try message(HostCall.request(window: "w", request: Data())),
      try message(HostPost.log(String(repeating: "l", count: (8 << 10) + 1))),
      try message(HostPost.keepDrafts(Data(count: HostPost.draftsLimit + 1))),
    ]

    for data in refused {
      let record = Record()

      host(record).post(data)
      try await settle()

      #expect(record.callCount == 0)
    }
  }

  @Test func aStaleProcessIsAnsweredOnceAndReachesNothing() async throws {
    let record = Record()
    let runnerHost = host(record, current: false)

    runnerHost.send(try message(HostCall.write(name: "notes.json", data: Data("[]".utf8), expected: nil))) { record.reply($0, $1) }
    runnerHost.post(try message(HostPost.log("line")))
    try await settle()

    #expect(record.replies.withLock { $0 } == ["The artifact's runner has stopped."])
    #expect(record.callCount == 0)
  }

  @Test func validCallsReachTheRuntime() async throws {
    let record = Record()
    let runnerHost = host(record)

    runnerHost.send(try message(HostCall.write(name: "notes.json", data: Data("[]".utf8), expected: nil))) { record.reply($0, $1) }
    runnerHost.send(try message(HostCall.request(window: "w", request: Data("{}".utf8)))) { record.reply($0, $1) }
    runnerHost.post(try message(HostPost.log("line")))
    runnerHost.post(try message(HostPost.keepDrafts(Data())))
    try await settle()

    #expect(record.replies.withLock { $0 } == [nil, nil])
    #expect(record.callCount == 4)
  }

  @Test func theGateTakes64Messages() async throws {
    let record = Record()
    let runnerHost = host(record)
    let line = try message(HostPost.log("line"))

    for _ in 0..<65 {
      runnerHost.post(line)
      try await Task.sleep(for: .milliseconds(2))
    }

    try await settle()
    #expect(record.callCount == 64)
  }

  @Test func theGateHolds16Pending() async throws {
    let record = Record()
    let runnerHost = host(record)
    let line = try message(HostPost.log("line"))

    // The test holds the main actor, so no accepted message finishes until it settles.
    for _ in 0..<17 { runnerHost.post(line) }

    try await settle()
    #expect(record.callCount == 16)
  }

  @Test func the128thRejectionStopsTheProcess() async throws {
    let record = Record()
    let runnerHost = host(record)
    let garbage = Data("not a post".utf8)

    for _ in 0..<127 { runnerHost.post(garbage) }

    try await settle()
    #expect(record.overloadCount == 0)

    runnerHost.post(garbage)
    runnerHost.post(try message(HostPost.log("after the stop")))
    try await settle()

    #expect(record.overloadCount == 1)
    #expect(record.callCount == 0)
  }
}
