import ClaudeWorkspace
import Foundation
import Observation

/// What the last /insights run left in Claude's usage-data folder: the report's advice and the sessions it counted.
public struct CoachReport: Sendable, Equatable {
  /// How a part of the report read.
  public enum Reading: Sendable, Equatable {
    /// /insights has not written it.
    case missing
    /// It is there, and nothing the Coach knows how to read is in it.
    case unreadable
    case read
  }

  public var advice: [CoachAdvice] = []
  public var adviceReading = Reading.missing
  public var sessions: [CoachSession] = []
  public var sessionsReading = Reading.missing
  /// When /insights wrote the report.
  public var date: Date?

  public init() {}

  /// Reads the report in `folder`.
  public static func read(from folder: URL) -> CoachReport {
    var report = CoachReport()
    let page = folder.appending(path: "report.html")
    report.date = modified(page)

    if report.date != nil {
      do {
        report.advice = CoachAdvice.all(in: try String(contentsOf: page, encoding: .utf8))
      } catch {
        log.error("Coach could not read \(page.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      }

      report.adviceReading = report.advice.isEmpty ? .unreadable : .read
    }

    if let sessions = CoachSession.all(in: folder) {
      report.sessions = sessions
      report.sessionsReading = sessions.isEmpty ? .missing : .read
    } else {
      report.sessionsReading = .unreadable
    }

    return report
  }

  /// When `file` last changed, nil when it is missing.
  static func modified(_ file: URL) -> Date? {
    do {
      return try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      log.error("Coach could not read the date of \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
      return nil
    }
  }
}

/// The insights report as the Coach last read it.
@MainActor @Observable
public final class CoachFindings {
  public private(set) var report = CoachReport()
  @ObservationIgnored private var isReading = false
  @ObservationIgnored private var hasRead = false
  @ObservationIgnored private let folder: URL

  public init(folder: URL = ClaudePaths.configDirectory.appending(path: "usage-data")) {
    self.folder = folder
  }

  /// Reads the report off the main actor when /insights has written it again since the last read, unless a read is under way.
  public func refresh() {
    guard !isReading else { return }

    isReading = true

    Task {
      let known = hasRead ? report.date : Date.distantPast
      let found = await Task.detached(priority: .utility) { [folder] in
        CoachReport.modified(folder.appending(path: "report.html")) == known ? nil : CoachReport.read(from: folder)
      }.value
      isReading = false
      hasRead = true

      if let found, found != report { report = found }
    }
  }
}
