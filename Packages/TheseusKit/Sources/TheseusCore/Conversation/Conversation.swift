import ClaudeEngine
import ClaudeWorkspace
import Foundation

/// One conversation's session and its process: starting it, starting it over in a worktree or on another model, and discarding a
/// blank one. A new conversation starts its process before its first prompt, so a blank one can still move to a worktree or a custom
/// model by starting over with nothing lost.
@MainActor @Observable
public final class Conversation {
  public typealias Settled = @MainActor (_ result: Result<Session, any Error>, _ generation: Int) -> Void

  public let project: URL
  /// Nil while the process starts, and after a failed start.
  public private(set) var session: Session?
  /// The newest start, or the session a conversation that already existed was given.
  @ObservationIgnored public private(set) var starting: Task<Session, any Error>?
  @ObservationIgnored public private(set) var startFailed = false
  /// The worktree a new conversation's process starts in, under `<repo>/.claude/worktrees/`.
  @ObservationIgnored public private(set) var worktree: String?
  /// The server and model a new conversation's process starts on; nil for Claude.
  @ObservationIgnored public private(set) var customModel: CustomModelRef?
  /// The project folder a new conversation's session is filed in when it starts.
  @ObservationIgnored public var folderId: String?
  @ObservationIgnored public var hasSent = false
  @ObservationIgnored public private(set) var isClosed = false
  /// Counts the starts, so only the newest one's session becomes the conversation's.
  @ObservationIgnored public private(set) var generation = 0
  /// Only a project in a git repository can start a conversation in a worktree.
  @ObservationIgnored public private(set) lazy var canUseWorktree = project.standardizedFileURL != workspace.scratchDirectory && WorkspaceTrust.gitRoot(of: project) != nil

  @ObservationIgnored private let workspace: Workspace
  @ObservationIgnored private let configure: @MainActor (inout SessionOptions) -> Void
  @ObservationIgnored private let authorize: Workspace.LaunchAuthorization
  @ObservationIgnored private let worktreeKept: @MainActor (ClaudeWorktree.Kept) async -> Void

  /// `configure` adjusts every launch's options, `authorize` approves the folder a launch starts in, and `worktreeKept` hears of a
  /// discarded blank session's worktree that was kept because removing it would lose work.
  public init(workspace: Workspace, project: URL, configure: @escaping @MainActor (inout SessionOptions) -> Void, authorize: @escaping Workspace.LaunchAuthorization, worktreeKept: @escaping @MainActor (ClaudeWorktree.Kept) async -> Void) {
    self.workspace = workspace
    self.project = project
    self.configure = configure
    self.authorize = authorize
    self.worktreeKept = worktreeKept
  }

  /// A conversation that has not sent a prompt.
  public var isBlank: Bool { !hasSent && session?.transcript.turns.isEmpty != false }
  /// A process that exited before its first prompt left nothing to resume, so it starts over like a failed start.
  public var needsStart: Bool { startFailed || (!hasSent && session?.live?.isRunning == false) }

  /// Takes a session that already exists. Its first send resumes it, unless its process is still running.
  public func attach(_ session: Session) {
    self.session = session
    hasSent = true
    starting = Task { session }
  }

  /// Starts the `claude` process, discarding the one before. `settled` hears how this start ended, with the start's generation: its
  /// session once that is the conversation's, which it no longer is after a later start or the close, or the error it failed with.
  public func start(settled: @escaping Settled) {
    if let session { discard(session) }

    session = nil
    generation += 1
    let starting = Task { [workspace, project, worktree, folderId, customModel, configure, authorize] in
      try await workspace.start(in: project, folderId: folderId, settings: .lastChosen, customModel: customModel, configure: { options in
        configure(&options)
        options.worktree = worktree.map { .named($0) }
      }, authorize: authorize)
    }
    self.starting = starting
    startFailed = false

    Task { [generation] in
      do {
        let session = try await starting.value
        guard !isClosed, self.generation == generation else { return }

        self.session = session
        settled(.success(session), generation)
      } catch {
        startFailed = true
        settled(.failure(error), generation)
      }
    }
  }

  /// Turns the worktree on or off for the next start. The CLI makes the worktree as its process starts, so the blank session's process
  /// is discarded first.
  public func toggleWorktree() {
    if let session { discard(session) }

    session = nil
    worktree = worktree == nil ? Self.worktreeName() : nil
  }

  /// Moves the next start to `ref`, or to Claude when nil. Discarding the old process removes its worktree, so the new one gets a
  /// worktree of its own.
  public func switchProvider(to ref: CustomModelRef?) {
    customModel = ref

    if worktree != nil { worktree = Self.worktreeName() }
  }

  /// The window is closing. A conversation that has sent a prompt keeps its process; one that never did is discarded once `sending`,
  /// the send in flight, has settled. The task returned ends once that is decided.
  @discardableResult public func close(after sending: Task<Void, Never>?) -> Task<Void, Never> {
    isClosed = true

    return Task {
      await sending?.value
      guard !hasSent, let starting else { return }

      // A failed start has already put up its own alert.
      do {
        let session = try await starting.value
        discard(session)
      } catch {}
    }
  }

  /// Also removes the worktree the blank session started in, with its branch, unless removing it would lose work.
  private func discard(_ session: Session) {
    Task { [workspace, worktree, project, worktreeKept] in
      do {
        try await workspace.close(session)
        guard let worktree, let made = try await ClaudeWorktree.list(in: project).first(where: { $0.name == worktree }) else { return }

        try await made.removeIfUntouched(from: project)
      } catch let kept as ClaudeWorktree.Kept {
        await worktreeKept(kept)
      } catch {
        log.error("Could not discard a blank session: \(error.localizedDescription)")
      }
    }
  }

  private static func worktreeName() -> String { "theseus-" + UUID().uuidString.prefix(8).lowercased() }
}
