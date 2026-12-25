import ClaudeWorkspace
import Foundation

/// One session as the insights report counted it, with the report's judgment of it when it judged that session.
public struct CoachSession: Sendable, Equatable, Identifiable {
  /// What the report's model made of a session.
  public struct Judgment: Sendable, Equatable {
    public let goal: String
    /// The report's word for how it came out, such as "mostly_achieved".
    public let outcome: String
    public let summary: String
    /// How often each kind of friction came up, by the report's name for it, such as "wrong_approach".
    public let friction: [String: Int]
    public let frictionDetail: String

    public init(goal: String, outcome: String, summary: String, friction: [String: Int], frictionDetail: String) {
      self.goal = goal
      self.outcome = outcome
      self.summary = summary
      self.friction = friction
      self.frictionDetail = frictionDetail
    }
  }

  public let id: String
  /// The path of the project the session files under: the folder it ran in, or the project of the worktree it ran in.
  public let project: String
  public let start: Date?
  public let firstPrompt: String
  public let minutes: Int
  public let prompts: Int
  public let interruptions: Int
  public let toolErrors: Int
  public let commits: Int
  public let linesAdded: Int
  public let linesRemoved: Int
  public let judgment: Judgment?

  public init(id: String, project: String, start: Date? = nil, firstPrompt: String = "", minutes: Int = 0, prompts: Int = 0, interruptions: Int = 0, toolErrors: Int = 0, commits: Int = 0, linesAdded: Int = 0, linesRemoved: Int = 0, judgment: Judgment? = nil) {
    self.id = id
    self.project = project
    self.start = start
    self.firstPrompt = firstPrompt
    self.minutes = minutes
    self.prompts = prompts
    self.interruptions = interruptions
    self.toolErrors = toolErrors
    self.commits = commits
    self.linesAdded = linesAdded
    self.linesRemoved = linesRemoved
    self.judgment = judgment
  }

  /// How many times any friction came up.
  public var frictionCount: Int { judgment?.friction.values.reduce(0, +) ?? 0 }
}

/// A file of the report's session-meta folder.
private struct SessionCounts: Decodable {
  let sessionId: String
  let projectPath: String?
  let startTime: String?
  let firstPrompt: String?
  let durationMinutes: Int?
  let userMessageCount: Int?
  let userInterruptions: Int?
  let toolErrors: Int?
  let gitCommits: Int?
  let linesAdded: Int?
  let linesRemoved: Int?
}

/// A file of the report's facets folder.
private struct SessionFacet: Decodable {
  let sessionId: String
  let underlyingGoal: String?
  let outcome: String?
  let briefSummary: String?
  let frictionCounts: [String: Int]?
  let frictionDetail: String?
}

extension CoachSession {
  /// The sessions the report counted in `folder`'s session-meta files, each with its judgment from the facets files, newest first.
  /// Nil when the folder has files and none reads.
  static func all(in folder: URL) -> [CoachSession]? {
    let counts: [SessionCounts] = decoded(in: folder.appending(path: "session-meta"))
    let facets: [SessionFacet] = decoded(in: folder.appending(path: "facets"))
    guard !counts.isEmpty || jsonFiles(in: folder.appending(path: "session-meta")).isEmpty else { return nil }

    let judgments = Dictionary(facets.map { ($0.sessionId, $0) }) { first, _ in first }
    let dates = ISO8601DateFormatter()
    dates.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

    let sessions = counts.map { counted in
      let judgment = judgments[counted.sessionId].map {
        Judgment(goal: $0.underlyingGoal ?? "", outcome: $0.outcome ?? "", summary: $0.briefSummary ?? "", friction: $0.frictionCounts ?? [:], frictionDetail: $0.frictionDetail ?? "")
      }
      // A worktree's sessions are its project's, as the workspace files them.
      let worktree = counted.projectPath.flatMap { ClaudePaths.worktree(of: URL(filePath: $0, directoryHint: .isDirectory)) }
      return CoachSession(id: counted.sessionId, project: worktree?.project.path ?? counted.projectPath ?? "", start: counted.startTime.flatMap { dates.date(from: $0) }, firstPrompt: counted.firstPrompt ?? "", minutes: counted.durationMinutes ?? 0, prompts: counted.userMessageCount ?? 0, interruptions: counted.userInterruptions ?? 0, toolErrors: counted.toolErrors ?? 0, commits: counted.gitCommits ?? 0, linesAdded: counted.linesAdded ?? 0, linesRemoved: counted.linesRemoved ?? 0, judgment: judgment)
    }

    return sessions.sorted { ($0.start ?? .distantPast, $0.id) > ($1.start ?? .distantPast, $1.id) }
  }

  private static func jsonFiles(in folder: URL) -> [URL] {
    do {
      return try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Coach could not list \(folder.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  /// Each JSON file of `folder` that decodes; one that does not is logged and left out.
  private static func decoded<File: Decodable>(in folder: URL) -> [File] {
    let decoder = JSONDecoder()
    decoder.keyDecodingStrategy = .convertFromSnakeCase

    return jsonFiles(in: folder).compactMap { file in
      do {
        return try decoder.decode(File.self, from: Data(contentsOf: file))
      } catch {
        log.error("Coach could not read \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        return nil
      }
    }
  }
}
