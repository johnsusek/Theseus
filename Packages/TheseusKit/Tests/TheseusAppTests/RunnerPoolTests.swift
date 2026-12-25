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

    #expect(try #require(pool.claim(folder("a"), online: false) { _ in nil }).runner.slot == 1)

    pool.failedToStart(1)
    #expect(pool.runner(of: folder("a")) == nil)
    #expect(try #require(pool.claim(folder("a"), online: false) { _ in nil }).runner.slot == 2)
    #expect(try #require(pool.claim(folder("b"), online: false) { _ in nil }).runner.slot == 3)

    pool.exited(2)
    #expect(try #require(pool.claim(folder("c"), online: false) { _ in nil }).runner.slot == 2)
    #expect(pool.failed == [1])
    #expect(!pool.allFailed(online: false))
  }

  @Test func noClaimSucceedsOnceEverySlotFailed() {
    let pool = RunnerPool(calls: calls)

    for slot in 1...8 {
      pool.failedToStart(slot)
    }

    #expect(pool.allFailed(online: false))
    #expect(!pool.allFailed(online: true))
    #expect(pool.claim(folder("a"), online: false) { folders in folders.first } == nil)
  }

  @Test func internetAppletsTakeOnlyTheNetworkedSlots() throws {
    let pool = RunnerPool(calls: calls)

    #expect(try #require(pool.claim(folder("radio"), online: true) { _ in nil }).runner.slot == 9)
    #expect(try #require(pool.claim(folder("notes"), online: false) { _ in nil }).runner.slot == 1)

    for slot in 10...16 {
      pool.failedToStart(slot)
    }

    var offered: [URL] = []
    #expect(pool.claim(folder("feed"), online: true) { folders in offered = folders; return nil } == nil)
    #expect(offered == [folder("radio")])
    #expect(RunnerPool.isOnline(9) && !RunnerPool.isOnline(8))
  }
}
