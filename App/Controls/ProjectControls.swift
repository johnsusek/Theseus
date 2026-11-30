import CryptoKit
import Foundation
import Observation

/// One project's controls: its `.claude/theseus-controls.json`, kept current with outside edits, and the processes of its runs.
@MainActor
@Observable
final class ProjectControls {
  let project: URL
  private(set) var controls: [Control] = []
  /// Why the controls file cannot be used, path included, for the UI to show. `controls` is empty while it is set.
  private(set) var problem: String?
  private(set) var runs: [String: ControlRun] = [:]
  @ObservationIgnored private let approvals: ControlApprovals
  @ObservationIgnored private var contents: Data?
  /// Runs when a run ends, with the control as it is then.
  @ObservationIgnored var onFinish: ((Control, ControlRun) -> Void)?
  /// How many runs of a control are kept besides the latest.
  private static let keptRuns = 4

  var file: URL { project.appending(path: ControlFile.path) }
  /// Holds each control's logs outside the checkout, where repository files cannot redirect writes or log rotation.
  let logs: URL

  init(project: URL, approvals: ControlApprovals) {
    self.project = project
    self.approvals = approvals
    let projectHash = SHA256.hash(data: Data(project.path.utf8)).map { String(format: "%02x", $0) }.joined()
    logs = URL.applicationSupportDirectory.appending(path: "Theseus/control-runs/\(projectHash)")
    reload()

    // Picks up hand edits, pulls and agents that edit the file directly.
    Task { [weak self] in
      while true {
        try? await Task.sleep(for: .seconds(1))
        guard let self else { return }

        self.reload()
      }
    }
  }

  func reload() {
    let data = try? Data(contentsOf: file)
    guard data != contents else { return }

    contents = data
    problem = nil

    guard let data else { return controls = [] }

    do {
      controls = try ControlFile.controls(from: data)
    } catch {
      controls = []
      problem = "\(file.path): \(error.localizedDescription)"
    }
  }

  func isApproved(_ control: Control, values: [String: String]) -> Bool {
    guard let command = try? control.rendered(values), let directory = try? workingDirectory(for: control) else { return false }

    return isApproved(control, command: command, directory: directory)
  }

  private func isApproved(_ control: Control, command: String, directory: URL) -> Bool {
    approvals.isApproved(control.approvalHash(command: command, directory: directory), in: project)
  }

  func approve(_ control: Control, command: String, directory: URL) {
    approvals.approve(control.approvalHash(command: command, directory: directory), in: project)
  }

  func workingDirectory(for control: Control) throws -> URL {
    let root = project.resolvingSymlinksInPath()
    let directory = (control.directory.map { root.appending(path: $0) } ?? root).resolvingSymlinksInPath()
    var isFolder: ObjCBool = false
    guard directory.pathComponents.starts(with: root.pathComponents),
          FileManager.default.fileExists(atPath: directory.path, isDirectory: &isFolder), isFolder.boolValue else {
      throw ControlError("\(control.title) needs a working directory inside \(project.path).")
    }

    return directory
  }

  func latestLog(_ id: String) -> URL { logs.appending(path: "\(id)/latest.log") }

  // MARK: Definitions

  /// Adds `control`, or replaces the one with its id.
  func set(_ control: Control) throws {
    try checkFile()
    var updated = controls

    if let index = updated.firstIndex(where: { $0.id == control.id }) { updated[index] = control } else { updated.append(control) }

    try Control.validate(updated)
    try write(updated)
  }

  /// Removes the control and stops its process.
  func remove(_ id: String) throws {
    try checkFile()
    _ = try control(id)
    stop(id)
    try write(controls.filter { $0.id != id })
  }

  func control(_ id: String) throws -> Control {
    guard let control = controls.first(where: { $0.id == id }) else {
      throw ControlError("No control has id \(id). The ids are: \(controls.isEmpty ? "none" : controls.map(\.id).joined(separator: ", ")).")
    }

    return control
  }

  /// Reads the file as it is now; one that does not parse is left for whoever broke it to fix.
  private func checkFile() throws {
    reload()

    if let problem { throw ControlError("\(problem)\nFix the file first; Theseus does not overwrite a controls file it cannot read.") }
  }

  private func write(_ updated: [Control]) throws {
    let data = Data(ControlFile.text(updated).utf8)
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: file, options: .atomic)
    contents = data
    controls = updated
  }

  // MARK: Runs

  /// Starts the control with `values` for its params, and returns once its process runs. `forAgent` when a tool call runs it: a
  /// button's failure is then the call's result, which the user need not see.
  func start(_ control: Control, values: [String: String] = [:], forAgent: Bool = false) async throws {
    try checkFile()
    let id = control.id
    guard try self.control(id) == control else { throw ControlError("\(control.title) changed. Choose it again before running it.") }

    let command = try control.rendered(values)
    let directory = try workingDirectory(for: control)
    guard isApproved(control, command: command, directory: directory) else { throw ControlError("\(control.title) needs the user's approval for this command in Theseus.") }
    guard runs[id]?.isRunning != true else { throw ControlError("\(control.title) is already running; its output is in \(latestLog(id).path).") }

    let log = try newLog(id)
    let header = Data("# \(control.title), started \(Date.now.formatted(date: .numeric, time: .standard))\n# in \(directory.path)\n$ \(command)\n\n".utf8)
    let started = ContinuousClock.now
    try header.write(to: log)
    let run = ControlRun(state: .running(since: .now), isDismissed: forAgent && control.kind == .button, log: log, outputOffset: UInt64(header.count))
    runs[id] = run

    do {
      let processId = try await startLogged(command, in: directory, log: log) { [weak self] outcome in self?.finish(id, runId: run.id, started: started, outcome: outcome) }
      guard runs[id]?.id == run.id, runs[id]?.isRunning == true else { return }

      runs[id]?.processId = processId

      // A stop that came while the process was starting.
      if runs[id]?.wasStopped == true { stop(id) }
    } catch {
      // Finding the login shell's PATH fails before any process exists, so nothing else ends the run.
      finish(id, runId: run.id, started: started, outcome: .failure(error))

      throw error
    }

    Task {
      while runs[id]?.id == run.id, runs[id]?.isRunning == true {
        let line = Self.tail(of: log, from: run.outputOffset, lines: 1).first

        if line != runs[id]?.lastLine { runs[id]?.lastLine = line }

        try? await Task.sleep(for: .milliseconds(500))
      }
    }
  }

  /// Signals the run's whole process group; the run finishes when the process exits.
  func stop(_ id: String) {
    guard runs[id]?.isRunning == true else { return }

    runs[id]?.wasStopped = true

    if let processId = runs[id]?.processId { stopProcessGroup(processId) }
  }

  func stopAll() {
    for id in runs.keys { stop(id) }
  }

  /// The user has seen how the run ended.
  func dismiss(_ id: String) {
    if runs[id]?.needsAttention == true { runs[id]?.isDismissed = true }
  }

  /// Returns the control's run once it is no longer running, or when `limit` passes.
  func wait(for id: String, limit: Duration) async -> ControlRun? {
    let deadline = ContinuousClock.now + limit

    while runs[id]?.isRunning == true, ContinuousClock.now < deadline, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }

    return runs[id]
  }

  /// The last lines of the run's output, its footer included once it finished.
  func output(of run: ControlRun, lines: Int) -> String { Self.tail(of: run.log, from: run.outputOffset, lines: lines).joined(separator: "\n") }

  private func finish(_ id: String, runId: UUID, started: ContinuousClock.Instant, outcome: Result<Int32, Error>) {
    guard let run = runs[id], run.id == runId, run.isRunning else { return }

    let log = run.log

    let duration = ContinuousClock.now - started
    var code: Int32 = 127

    func append(_ text: String) {
      guard let handle = try? FileHandle(forWritingTo: log) else { return }

      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data(text.utf8))
      try? handle.close()
    }

    switch outcome {
    case .success(let exit): code = exit
    case .failure(let error): append("Could not start: \(error.localizedDescription)\n")
    }

    runs[id]?.lastLine = Self.tail(of: log, from: run.outputOffset, lines: 1).first
    append("\n# exit code \(code) after \(duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, fractionalPart: .show(length: 1))))\n")
    runs[id]?.processId = nil
    runs[id]?.ended = .now
    runs[id]?.state = .finished(exitCode: code, duration: duration)

    if let control = controls.first(where: { $0.id == id }), let run = runs[id] { onFinish?(control, run) }
  }

  /// Moves the control's last `latest.log` aside under its start time, deletes runs past `keptRuns`, and returns the path for the new run.
  private func newLog(_ id: String) throws -> URL {
    let manager = FileManager.default
    let latest = latestLog(id)
    let folder = latest.deletingLastPathComponent()
    try manager.createDirectory(at: folder, withIntermediateDirectories: true)

    if let created = try? latest.resourceValues(forKeys: [.creationDateKey]).creationDate {
      let name = created.formatted(.iso8601.year().month().day().dateSeparator(.dash).time(includingFractionalSeconds: false).timeSeparator(.omitted))
      let archived = folder.appending(path: name + ".log")
      try? manager.removeItem(at: archived)
      try manager.moveItem(at: latest, to: archived)
    }

    let older = try manager.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".log") && $0 != "latest.log" }.sorted()

    for name in older.dropLast(Self.keptRuns) { try? manager.removeItem(at: folder.appending(path: name)) }

    return latest
  }

  /// The last `lines` lines with text in them from `offset` on, read from at most the final 64 KB, without terminal escapes.
  private static func tail(of log: URL, from offset: UInt64, lines: Int) -> [String] {
    guard let handle = try? FileHandle(forReadingFrom: log) else { return [] }
    defer { try? handle.close() }

    let end = (try? handle.seekToEnd()) ?? 0
    try? handle.seek(toOffset: max(offset, end > 65536 ? end - 65536 : 0))
    let text = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self).replacing(/\u{1B}\[[0-9;?]*[A-Za-z]/, with: "")

    // A carriage return alone redraws a progress line, so each redraw counts as a line of its own.
    return Array(text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.suffix(lines))
  }
}

/// Every project's controls, shared by all of that project's windows and conversations, so the user and the agent see the same runs.
@MainActor
final class Controls {
  private let approvals = ControlApprovals(file: URL.applicationSupportDirectory.appending(path: "Theseus/control-approvals.json"))
  private var projects: [URL: ProjectControls] = [:]
  /// Runs when any project's run ends.
  var onFinish: ((ProjectControls, Control, ControlRun) -> Void)?

  func project(_ folder: URL) -> ProjectControls {
    let key = folder.standardizedFileURL
    if let existing = projects[key] { return existing }

    let created = ProjectControls(project: key, approvals: approvals)
    created.onFinish = { [weak self, unowned created] control, run in self?.onFinish?(created, control, run) }
    projects[key] = created
    return created
  }

  func stopAll() {
    for project in projects.values { project.stopAll() }
  }
}
