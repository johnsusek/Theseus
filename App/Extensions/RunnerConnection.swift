import Foundation
import TheseusCore
@_spi(Host) import TheseusExtensionKit

/// What a runner's process may ask of Theseus, answered for the artifact its slot holds.
struct RunnerHostCalls: Sendable {
  var log: @MainActor @Sendable (_ slot: Int, _ line: String) -> Void
  /// Writes a data file, or with nil data removes a record.
  var write: @MainActor @Sendable (_ slot: Int, _ name: String, _ data: Data?, _ expected: Data?) async -> (Data?, String?)
  var keepDrafts: @MainActor @Sendable (_ slot: Int, _ drafts: Data) -> Void
  var request: @MainActor @Sendable (_ slot: Int, _ window: String, _ request: Data) async throws -> Data
  /// A new process connected, before any build loads in it.
  var connected: @MainActor @Sendable (_ slot: Int) -> Void
  /// The process exited without Theseus asking.
  var exited: @MainActor @Sendable (_ slot: Int) -> Void
}

/// Takes what an artifact logs, the data files it writes and its context's requests, which arrive off the main thread. Calls from a
/// process the slot has since let go of are refused. An app's process gets the same, with its hello. Every message is untrusted: one
/// that is too large, does not decode or exceeds its limits counts against the gate and is refused.
class RunnerHost: NSObject, ExtensionRunnerHostProtocol {
  /// The largest message is a full set of drafts.
  static let messageLimit = HostPost.draftsLimit + (1 << 20)

  private let slot: Int
  private let host: RunnerHostCalls
  private let current: @MainActor @Sendable () -> Bool
  private let overloaded: @MainActor @Sendable () -> Void
  private let gate = RunnerMessageGate()

  init(slot: Int, host: RunnerHostCalls, current: @escaping @MainActor @Sendable () -> Bool, overloaded: @escaping @MainActor @Sendable () -> Void) {
    self.slot = slot
    self.host = host
    self.current = current
    self.overloaded = overloaded
  }

  func send(_ message: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    guard let call: HostCall = decode(message) else { return reply(nil, "Theseus could not read the app's message.") }
    guard admit(call.isWithinLimits) else { return reply(nil, call.refusal) }

    Task { @MainActor [slot, host, current, gate] in
      defer { gate.finish() }
      guard current() else { return reply(nil, "The artifact's runner has stopped.") }

      switch call {
      case .write(let name, let data, let expected):
        let (change, failure) = await host.write(slot, name, data, expected)
        reply(change, failure)
      case .remove(let name, let expected):
        let (change, failure) = await host.write(slot, name, nil, expected)
        reply(change, failure)
      case .request(let window, let request):
        do {
          reply(try await host.request(slot, window, request), nil)
        } catch {
          reply(nil, error.localizedDescription)
        }
      }
    }
  }

  func post(_ message: Data) {
    guard let notice: HostPost = decode(message), admit(notice.isWithinLimits) else { return }

    Task { @MainActor [slot, host, current, gate] in
      defer { gate.finish() }
      guard current() else { return }

      switch notice {
      case .log(let line): host.log(slot, line)
      case .keepDrafts(let drafts): host.keepDrafts(slot, drafts)
      }
    }
  }

  /// Counts the calls a process makes beside its messages, under the same limits, so the artifact's own traffic cannot crowd out its
  /// shell's.
  private let callGate = RunnerMessageGate()

  /// What `run` did with a call.
  enum Taken {
    case runs
    /// Outside its limits, or over the gate's rate or pending count.
    case overLimits
    /// Another call taken alone runs.
    case busy
    /// A gate stopped the process for exceeding its limits.
    case stopped
  }

  /// Runs a call a process makes beside its messages, such as an app's shell reporting on its window, as `send(_:reply:)` runs a
  /// message: refused through the calls' gate unless `isWithinLimits`, then `work` on the main actor while the slot still holds the
  /// process, else `stopped`. A call `alone` is refused while another one taken alone runs.
  @discardableResult
  func run(_ isWithinLimits: Bool, alone: Bool = false, stopped: @escaping @MainActor @Sendable () -> Void = {}, _ work: @escaping @MainActor @Sendable () async -> Void) -> Taken {
    switch callGate.admit(isWithinLimits) {
    case .accepted:
      break
    case .rejected:
      return gate.isStopped || callGate.isStopped ? .stopped : .overLimits
    case .stop:
      Task { @MainActor [overloaded] in overloaded() }
      return .stopped
    }

    guard !alone || callGate.enterAlone() else {
      callGate.finish()
      return .busy
    }

    Task { @MainActor [current, callGate] in
      defer {
        callGate.finish()

        if alone { callGate.leaveAlone() }
      }
      guard current() else { return stopped() }

      await work()
    }
    return .runs
  }

  /// A message over the size cap, or one that does not decode, is refused through the gate.
  private func decode<Message: RunnerMessage>(_ message: Data) -> Message? {
    guard message.count <= Self.messageLimit else {
      _ = admit(false)
      return nil
    }

    do {
      return try Message(message: message)
    } catch {
      _ = admit(false)
      return nil
    }
  }

  private func admit(_ valid: Bool) -> Bool {
    switch gate.admit(valid) {
    case .accepted: return true
    case .rejected: return false
    case .stop:
      Task { @MainActor [overloaded] in overloaded() }
      return false
    }
  }
}

private final class RunnerMessageGate: @unchecked Sendable {
  enum Admission { case accepted, rejected, stop }

  private let lock = NSLock()
  private var window = ContinuousClock.now
  private var count = 0
  private var pending = 0
  private var rejected = 0
  private var stopped = false

  func admit(_ valid: Bool) -> Admission {
    lock.lock()
    defer { lock.unlock() }

    guard !stopped else { return .rejected }

    let now = ContinuousClock.now

    if window.duration(to: now) >= .seconds(1) {
      window = now
      count = 0
      rejected = 0
    }

    guard valid, count < 64, pending < 16 else {
      rejected += 1
      guard rejected >= 128 else { return .rejected }

      stopped = true
      return .stop
    }

    count += 1
    pending += 1
    return .accepted
  }

  func finish() {
    lock.lock()
    pending -= 1
    lock.unlock()
  }

  /// Whether too many refusals stopped the gate, which then refuses everything.
  var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }

    return stopped
  }

  /// Whether a call taken alone runs.
  private var aloneRunning = false

  func enterAlone() -> Bool {
    lock.lock()
    defer { lock.unlock() }

    guard !aloneRunning else { return false }

    aloneRunning = true
    return true
  }

  func leaveAlone() {
    lock.lock()
    aloneRunning = false
    lock.unlock()
  }
}

/// What Theseus takes from a runner or an app's process.
extension HostCall {
  var isWithinLimits: Bool {
    switch self {
    case .write(let name, let data, let expected): name.utf8.count <= 255 && data.count <= ArtifactRoutes.fileLimit && (expected?.count ?? 0) <= ArtifactRoutes.fileLimit
    case .remove(let name, let expected): name.utf8.count <= 255 && (expected?.count ?? 0) <= ArtifactRoutes.fileLimit
    case .request(let window, let request): window.utf8.count <= 64 && request.count <= 1 << 20
    }
  }

  var refusal: String {
    switch self {
    case .write, .remove: "The app exceeded its runner write limits."
    case .request: "The app exceeded its runner request limits."
    }
  }
}

extension HostPost {
  /// Room for a draft and its expected value for every data file, as base64 JSON.
  static let draftsLimit = 32 << 20

  var isWithinLimits: Bool {
    switch self {
    case .log(let line): line.utf8.count <= 8 << 10
    case .keepDrafts(let drafts): drafts.count <= Self.draftsLimit
    }
  }
}

/// What a failed call says, in the words of the process it went to.
struct RunnerWords: Sendable {
  var timeout: String
  var disconnected: String
  var noReply: String
  var tooManyMounts: String
  var tooLarge: String

  static let runner = RunnerWords(timeout: "The artifact's runner did not respond. Restart the artifact to try again.", disconnected: "The artifact's runner is disconnected.", noReply: "The runner did not reply.", tooManyMounts: "The app declared too many tabs or lists.", tooLarge: "The runner's reply is larger than 32 MB.")
  static let app = RunnerWords(timeout: "The app did not respond.", disconnected: "The app is disconnected.", noReply: "The app did not reply.", tooManyMounts: "The app declared too many tabs, lists or windows.", tooLarge: "The app's reply is larger than 32 MB.")
}

/// How long Theseus waits for a runner's or an app process's reply, and the most it takes.
extension RunnerCall {
  var timeout: Duration {
    guard case .load = self else { return .seconds(10) }

    return .seconds(20)
  }

  func replyLimit(_ words: RunnerWords) -> (bytes: Int, refusal: String) {
    switch self {
    // The probe is answered with empty data.
    case .probe: (0, words.tooLarge)
    case .load: (RunnerContents.replyLimit, words.tooManyMounts)
    case .loadReport: (1 << 20, "The load report is larger than 1 MB.")
    // The copied text is at most 64 KB, which JSON escaping can grow several times over.
    case .act(_, .copySelection): (RunnerContents.replyLimit * 2, "The clipboard reply is larger than 512 KB.")
    // A read of a large scene or a picture of a large tab stays well under this.
    case .act: (32 << 20, words.tooLarge)
    }
  }
}

/// The kit compiles TheseusCore's capability declaration as its own, so the runner's capabilities are their twins by name.
extension Set<TheseusCore.ArtifactCapability> {
  /// The capabilities as the runner's kit declares them, in name order.
  var forRunner: [TheseusExtensionKit.ArtifactCapability] { map(\.rawValue).sorted().compactMap(TheseusExtensionKit.ArtifactCapability.init(rawValue:)) }
}

struct RunnerTimeout: LocalizedError {
  let errorDescription: String?
}

@MainActor
extension NSXPCConnection {
  func post(_ call: RunnerPost) {
    do {
      (remoteObjectProxy as? ExtensionRunnerProtocol)?.post(try call.message())
    } catch {
      log.error("A runner call was not encoded: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Makes a call of the runner or app process on the other end, whose failures say `words`. Throws `RunnerTimeout` when no reply
  /// comes within the call's timeout, the transport's error when the process is gone, and the process's own failure.
  func reply(to call: RunnerCall, words: RunnerWords) async throws -> Data {
    let message = try call.message()
    let limit = call.replyLimit(words)
    let (stream, result) = AsyncThrowingStream<Data, Error>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let deadline = Task {
      do {
        try await Task.sleep(for: call.timeout)
        result.finish(throwing: RunnerTimeout(errorDescription: words.timeout))
      } catch {}
    }
    defer { deadline.cancel() }

    guard let proxy = remoteObjectProxyWithErrorHandler({ @Sendable error in result.finish(throwing: error) }) as? ExtensionRunnerProtocol else {
      throw ToolFailure(words.disconnected)
    }

    proxy.send(message) { data, failure in
      guard let data else { return result.finish(throwing: ToolFailure(failure ?? words.noReply)) }

      result.yield(data)
      result.finish()
    }

    var iterator = stream.makeAsyncIterator()
    guard let data = try await iterator.next() else { throw CancellationError() }
    guard data.count <= limit.bytes else { throw ToolFailure(limit.refusal) }

    return data
  }
}
