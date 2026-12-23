import Foundation

/// What a runner's process may ask of its host, answered for the applet its slot holds.
package struct RunnerHostCalls: Sendable {
  package var log: @MainActor @Sendable (_ slot: Int, _ line: String) -> Void
  /// Writes a data file, or with nil data removes a record.
  package var write: @MainActor @Sendable (_ slot: Int, _ name: String, _ data: Data?, _ expected: Data?) async -> (Data?, String?)
  package var keepDrafts: @MainActor @Sendable (_ slot: Int, _ drafts: Data) -> Void
  package var request: @MainActor @Sendable (_ slot: Int, _ window: String, _ request: Data) async throws -> Data
  /// The process exited without its host asking.
  package var exited: @MainActor @Sendable (_ slot: Int) -> Void

  package init(
    log: @escaping @MainActor @Sendable (_ slot: Int, _ line: String) -> Void,
    write: @escaping @MainActor @Sendable (_ slot: Int, _ name: String, _ data: Data?, _ expected: Data?) async -> (Data?, String?),
    keepDrafts: @escaping @MainActor @Sendable (_ slot: Int, _ drafts: Data) -> Void,
    request: @escaping @MainActor @Sendable (_ slot: Int, _ window: String, _ request: Data) async throws -> Data,
    exited: @escaping @MainActor @Sendable (_ slot: Int) -> Void
  ) {
    self.log = log
    self.write = write
    self.keepDrafts = keepDrafts
    self.request = request
    self.exited = exited
  }
}

/// Takes what an applet logs, the data files it writes and its context's requests, which arrive off the main thread. Calls from a
/// process the slot has since let go of are refused. An applet's process gets the same, with its hello. Every message is untrusted: one
/// that is too large, does not decode or exceeds its limits counts against the gate and is refused.
package final class RunnerHost: NSObject, AppletRunnerHostProtocol {
  /// The largest message is a full set of drafts.
  package static let messageLimit = HostPost.draftsLimit + (1 << 20)

  private let slot: Int
  private let host: RunnerHostCalls
  private let current: @MainActor @Sendable () -> Bool
  private let overloaded: @MainActor @Sendable () -> Void
  private let gate = RunnerMessageGate()

  package init(slot: Int, host: RunnerHostCalls, current: @escaping @MainActor @Sendable () -> Bool, overloaded: @escaping @MainActor @Sendable () -> Void) {
    self.slot = slot
    self.host = host
    self.current = current
    self.overloaded = overloaded
  }

  package func send(_ message: Data, reply: @escaping @Sendable (Data?, String?) -> Void) {
    guard let call: HostCall = decode(message) else { return reply(nil, "The applet's message could not be read.") }
    guard admit(call.isWithinLimits) else { return reply(nil, call.refusal) }

    Task { @MainActor [slot, host, current, gate] in
      defer { gate.finish() }
      guard current() else { return reply(nil, "The applet's runner has stopped.") }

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

  package func post(_ message: Data) {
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

  /// Counts the calls a process makes beside its messages, under the same limits, so the applet's own traffic cannot crowd out its
  /// shell's.
  private let callGate = RunnerMessageGate()

  /// What `run` did with a call.
  package enum Taken {
    case runs
    /// Outside its limits, or over the gate's rate or pending count.
    case overLimits
    /// Another call taken alone runs.
    case busy
    /// A gate stopped the process for exceeding its limits.
    case stopped
  }

  /// Runs a call a process makes beside its messages, such as an applet's shell reporting on its window, as `send(_:reply:)` runs a
  /// message: refused through the calls' gate unless `isWithinLimits`, then `work` on the main actor while the slot still holds the
  /// process, else `stopped`. A call `alone` is refused while another one taken alone runs.
  @discardableResult
  package func run(_ isWithinLimits: Bool, alone: Bool = false, stopped: @escaping @MainActor @Sendable () -> Void = {}, _ work: @escaping @MainActor @Sendable () async -> Void) -> Taken {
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

/// What a host takes from a runner or an applet's process.
extension HostCall {
  package var isWithinLimits: Bool {
    switch self {
    case .write(let name, let data, let expected): name.utf8.count <= 255 && data.count <= ArtifactRoutes.fileLimit && (expected?.count ?? 0) <= ArtifactRoutes.fileLimit
    case .remove(let name, let expected): name.utf8.count <= 255 && (expected?.count ?? 0) <= ArtifactRoutes.fileLimit
    case .request(let window, let request): window.utf8.count <= 64 && request.count <= 1 << 20
    }
  }

  package var refusal: String {
    switch self {
    case .write, .remove: "The applet exceeded its runner write limits."
    case .request: "The applet exceeded its runner request limits."
    }
  }
}

extension HostPost {
  /// Room for a draft and its expected value for every data file, as base64 JSON.
  package static let draftsLimit = 32 << 20

  package var isWithinLimits: Bool {
    switch self {
    case .log(let line): line.utf8.count <= 8 << 10
    case .keepDrafts(let drafts): drafts.count <= Self.draftsLimit
    }
  }
}

/// What a failed call says, in the words of the process it went to.
package struct RunnerWords: Sendable {
  var timeout: String
  var disconnected: String
  var noReply: String
  var tooManyMounts: String
  var tooLarge: String

  package static let runner = RunnerWords(timeout: "The applet's runner did not respond. Restart the applet to try again.", disconnected: "The applet's runner is disconnected.", noReply: "The runner did not reply.", tooManyMounts: "The applet declared too many tabs or lists.", tooLarge: "The runner's reply is larger than 32 MB.")
  package static let applet = RunnerWords(timeout: "The applet did not respond.", disconnected: "The applet is disconnected.", noReply: "The applet did not reply.", tooManyMounts: "The applet declared too many tabs, lists or windows.", tooLarge: "The applet's reply is larger than 32 MB.")
}

/// How long a host waits for a runner's or an applet process's reply, and the most it takes.
extension RunnerCall {
  package var timeout: Duration {
    guard case .load = self else { return .seconds(10) }

    return .seconds(20)
  }

  package func replyLimit(_ words: RunnerWords) -> (bytes: Int, refusal: String) {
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

/// The kit compiles TheseusCore's capability declaration as its own, so the runner decodes these by name as its own.
extension Set<AppletCapability> {
  /// The capabilities in name order.
  package var forRunner: [AppletCapability] { sorted { $0.rawValue < $1.rawValue } }
}

package struct RunnerTimeout: LocalizedError {
  package let errorDescription: String?
}

@MainActor
extension NSXPCConnection {
  package func post(_ call: RunnerPost) {
    do {
      (remoteObjectProxy as? AppletRunnerProtocol)?.post(try call.message())
    } catch {
      log.error("A runner call was not encoded: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Makes a call of the runner or applet process on the other end, whose failures say `words`. Throws `RunnerTimeout` when no reply
  /// comes within the call's timeout, the transport's error when the process is gone, and the process's own failure.
  package func reply(to call: RunnerCall, words: RunnerWords) async throws -> Data {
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

    guard let proxy = remoteObjectProxyWithErrorHandler({ @Sendable error in result.finish(throwing: error) }) as? AppletRunnerProtocol else {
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
