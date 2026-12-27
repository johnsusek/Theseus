import Foundation
import Testing
@testable import TheseusApp
import TheseusCore

/// Claims only take free slots here: eviction and release stop a runner, which clears that slot's build folder in the real caches.
@MainActor
@Suite struct RunnerPoolTests {
  private let calls = RunnerHostCalls(
    log: { _, _ in },
    write: { _, _, _, _ in (nil, nil) },
    keepDrafts: { _, _ in },
    request: { _, _, _ in Data() },
    exited: { _ in }
  )

  private func folder(_ name: String) -> URL { URL(filePath: "/tmp/RunnerPoolTests/\(name)", directoryHint: .isDirectory) }

  @Test func anAppletMovesPastASlotThatFailedToStart() throws {
    let pool = RunnerPool(calls: calls)

    #expect(try #require(pool.claim(folder("a")) { _ in nil }).runner.slot == 1)

    pool.failedToStart(1)
    #expect(pool.runner(of: folder("a")) == nil)
    #expect(try #require(pool.claim(folder("a")) { _ in nil }).runner.slot == 2)
    #expect(try #require(pool.claim(folder("b")) { _ in nil }).runner.slot == 3)

    pool.exited(2)
    #expect(try #require(pool.claim(folder("c")) { _ in nil }).runner.slot == 2)
    #expect(pool.failed == [1])
    #expect(!pool.allFailed)
  }

  @Test func noClaimSucceedsOnceEverySlotFailed() {
    let pool = RunnerPool(calls: calls)

    for slot in 1...8 {
      pool.failedToStart(slot)
    }

    #expect(pool.allFailed)
    #expect(pool.claim(folder("a")) { folders in folders.first } == nil)
  }

  @Test func aFullPoolOffersTheRunningAppletsForEviction() throws {
    let pool = RunnerPool(calls: calls)

    #expect(try #require(pool.claim(folder("radio")) { _ in nil }).runner.slot == 1)

    for slot in 2...8 {
      pool.failedToStart(slot)
    }

    var offered: [URL] = []
    #expect(pool.claim(folder("feed")) { folders in offered = folders; return nil } == nil)
    #expect(offered == [folder("radio")])
  }
}
