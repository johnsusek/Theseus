import Foundation
import Testing
import Triggers

@Suite struct TriggerTests {
  private let path = "/Users/someone/Code/App/.claude/triggers/briefing.md"
  private var calendar: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
  }

  private func date(_ text: String) -> Date {
    let format = DateFormatter()
    format.calendar = calendar
    format.timeZone = calendar.timeZone
    format.locale = Locale(identifier: "en_US_POSIX")
    format.dateFormat = "yyyy-MM-dd HH:mm"
    return format.date(from: text)!
  }

  @Test func parsesFrontmatterAndBody() throws {
    let text = """
      ---
      name: Morning briefing
      on: schedule
      every: weekday
      at: 07:30
      model: haiku
      allow: Read, Edit(ledger/**)
      gate: scripts/has-news.sh
      notify: true
      list-runs: true
      ---

      Write the briefing.
      """
    let file = try TriggerFile.parse(text, path: path)

    #expect(file.name == "Morning briefing")
    #expect(file.model == "haiku")
    #expect(file.allow == ["Read", "Edit(ledger/**)"])
    #expect(file.gate == "scripts/has-news.sh")
    #expect(file.notify)
    #expect(file.listRuns)
    #expect(file.permissionMode == "dontAsk")
    #expect(file.prompt == "Write the briefing.")
    #expect(file.project.path == "/Users/someone/Code/App")
    #expect(file.event == .schedule(.cron(Cron("30 7 * * 1-5")!)))
  }

  @Test func namesFromTheFileAndResolvesRelativePaths() throws {
    let file = try TriggerFile.parse("---\non: file\npath: inbox\n---\nFile it.", path: path)

    #expect(file.name == "briefing")
    #expect(file.event == .file(URL(filePath: "/Users/someone/Code/App/inbox")))
  }

  @Test func stripsOnlyOneMatchingPairOfQuotes() throws {
    let gate = { (value: String) in try TriggerFile.parse("---\non: manual\ngate: \(value)\n---\n", path: self.path).gate }

    #expect(try gate("git log -1 --since=\"1 day ago\"") == "git log -1 --since=\"1 day ago\"")
    #expect(try gate("\"$HOME/bin/check\" \"$X\"") == "\"$HOME/bin/check\" \"$X\"")
    #expect(try gate("'scripts/has-news.sh'") == "scripts/has-news.sh")
    #expect(try gate("\"x'") == "\"x'")
  }

  @Test func reportsProblems() {
    #expect(throws: TriggerFile.Problem.noFrontmatter) { try TriggerFile.parse("Just a prompt", path: path) }
    #expect(throws: TriggerFile.Problem.missingKey("on")) { try TriggerFile.parse("---\nname: x\n---\n", path: path) }
    #expect(throws: TriggerFile.Problem.missingKey("every")) { try TriggerFile.parse("---\non: schedule\n---\n", path: path) }
    #expect(throws: TriggerFile.Problem.badValue(key: "at", value: "7")) { try TriggerFile.parse("---\non: schedule\nevery: day\nat: 7\n---\n", path: path) }
    #expect(throws: TriggerFile.Problem.badValue(key: "cron", value: "61 * * * *")) { try TriggerFile.parse("---\non: schedule\ncron: 61 * * * *\n---\n", path: path) }
    #expect(throws: TriggerFile.Problem.badValue(key: "permission-mode", value: "yolo")) { try TriggerFile.parse("---\non: manual\npermission-mode: yolo\n---\n", path: path) }
  }

  @Test func compilesEveryToCron() throws {
    #expect(try Schedule(["every": "hour", "at": ":15"]) == .cron(Cron("15 * * * *")!))
    #expect(try Schedule(["every": "hour"]) == .cron(Cron("0 * * * *")!))
    #expect(throws: TriggerFile.Problem.self) { try Schedule(["every": "hour", "at": "oops"]) }
    #expect(throws: TriggerFile.Problem.self) { try Schedule(["every": "hour", "at": ":xx"]) }
    #expect(try Schedule(["every": "day", "at": "6:05"]) == .cron(Cron("5 6 * * *")!))
    #expect(try Schedule(["every": "week", "at": "9:00", "day": "Friday"]) == .cron(Cron("0 9 * * 5")!))
    #expect(throws: TriggerFile.Problem.badValue(key: "day", value: "someday")) { try Schedule(["every": "week", "at": "9:00", "day": "someday"]) }
  }

  @Test(arguments: ["60/5 * * * *", "* 24/2 * * *", "* * 32/3 * *", "* * 0/3 * *", "* * * 13/2 *", "* * * 0/2 *", "* * * * 8/2", "-1/5 * * * *"])
  func rejectsAnOutOfRangeSteppedStart(_ expression: String) {
    #expect(Cron(expression) == nil)
  }

  @Test func findsTheNextCronTime() {
    let weekdays = Cron("30 7 * * 1-5")!

    // 2026-12-04 is a Friday.
    #expect(weekdays.next(after: date("2026-12-04 07:00"), calendar: calendar) == date("2026-12-04 07:30"))
    #expect(weekdays.next(after: date("2026-12-04 07:30"), calendar: calendar) == date("2026-12-07 07:30"))
    #expect(Cron("*/20 * * * *")!.next(after: date("2026-12-04 10:41"), calendar: calendar) == date("2026-12-04 11:00"))
    #expect(Cron("0 0 1 1 *")!.next(after: date("2026-12-04 10:41"), calendar: calendar) == date("2027-01-01 00:00"))
    // Both day fields restricted: the 1st or any Sunday.
    #expect(Cron("0 9 1 * 0")!.next(after: date("2026-12-04 10:00"), calendar: calendar) == date("2026-12-06 09:00"))
    #expect(Cron("0 9 * * 7")!.next(after: date("2026-12-04 10:00"), calendar: calendar) == date("2026-12-06 09:00"))
  }

  @Test func runsOnceForEveryMissedTime() {
    let daily = Schedule.cron(Cron("0 7 * * *")!)
    let approved = date("2026-12-01 12:00")
    let now = date("2026-12-04 10:00")

    #expect(daily.due(approvedAt: approved, runs: [], now: now, calendar: calendar) == date("2026-12-04 07:00"))

    let ran = TriggerRun(cause: .schedule, scheduledFor: date("2026-12-04 07:00"), started: date("2026-12-04 07:00"), outcome: .succeeded)
    #expect(daily.due(approvedAt: approved, runs: [ran], now: now, calendar: calendar) == nil)
    #expect(daily.due(approvedAt: date("2026-12-04 08:00"), runs: [], now: now, calendar: calendar) == nil)
    // Nothing older than seven days is caught up.
    #expect(daily.due(approvedAt: date("2026-01-01 00:00"), runs: [], now: now, calendar: calendar) == date("2026-12-04 07:00"))
  }

  @Test func trimmingKeepsTheRunTheScheduleCountsFrom() {
    let once = Schedule.once(date("2026-12-04 09:00"))
    let scheduled = TriggerRun(cause: .schedule, scheduledFor: date("2026-12-04 09:00"), started: date("2026-12-04 09:00"), outcome: .succeeded)
    let manual = (0..<TriggerRun.kept).map { TriggerRun(cause: .request, started: date("2026-12-04 09:30").addingTimeInterval(Double($0)), outcome: .succeeded) }
    let runs = TriggerRun.trimmed([scheduled] + manual)

    #expect(runs.count == TriggerRun.kept + 1)
    #expect(once.due(approvedAt: date("2026-12-01 00:00"), runs: runs, now: date("2026-12-04 10:00"), calendar: calendar) == nil)
    #expect(TriggerRun.trimmed(Array(manual)).count == TriggerRun.kept)
  }

  @Test func everyMinuteCatchesUpAWeekQuickly() {
    let minutely = Schedule.cron(Cron("* * * * *")!)
    let now = date("2026-12-04 10:00").addingTimeInterval(30)
    let started = ContinuousClock.now

    #expect(minutely.due(approvedAt: date("2026-11-01 00:00"), runs: [], now: now, calendar: calendar) == date("2026-12-04 10:00"))
    #expect(ContinuousClock.now - started < .seconds(1))
    #expect(Schedule.cron(Cron("0 7 * * *")!).latestDue(after: date("2026-12-04 07:00"), upTo: date("2026-12-04 10:00"), calendar: calendar) == nil)
    #expect(Schedule.cron(Cron("30 9 * * 1-5")!).latestDue(after: date("2026-12-04 07:00"), upTo: date("2026-12-07 09:00"), calendar: calendar) == date("2026-12-04 09:30"))
  }

  @Test func onceFiresOnlyOnce() {
    let once = Schedule.once(date("2026-12-04 09:00"))
    let ran = TriggerRun(cause: .schedule, scheduledFor: date("2026-12-04 09:00"), started: date("2026-12-04 09:00"), outcome: .succeeded)

    #expect(once.due(approvedAt: date("2026-12-01 00:00"), runs: [], now: date("2026-12-04 10:00"), calendar: calendar) == date("2026-12-04 09:00"))
    #expect(once.due(approvedAt: date("2026-12-01 00:00"), runs: [ran], now: date("2026-12-04 10:00"), calendar: calendar) == nil)
    #expect(once.next(after: date("2026-12-04 10:00")) == nil)
  }

  @Test func storeKeepsRegistryRunsAndRequests() throws {
    let store = TriggerStore(folder: FileManager.default.temporaryDirectory.appending(path: "TriggerTests-\(UUID().uuidString)", directoryHint: .isDirectory))
    defer { removeTestFolder(store.folder) }
    let (path, hash) = try makeApprovedTrigger(in: store)
    let registry = try store.readRegistry()
    let run = TriggerRun(cause: .request, started: Date(timeIntervalSince1970: 1_800_000_000), outcome: .succeeded, session: "s1")
    try store.writeRuns([run], for: path)
    try store.requestRun(path)

    #expect(registry.triggers[path]?.hash == hash)
    #expect(try store.readRuns(path) == [run])
    let waiting = store.waitingRequests()
    #expect(waiting.map(\.request) == [TriggerRequest(path: path, hash: hash)])

    let file = try #require(waiting.first?.file)
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    #expect(store.waitingRequests().isEmpty)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    #expect(store.waitingRequests().first?.file == file)

    try Data((TriggerFile.template + "\nEdited").utf8).write(to: URL(filePath: path))
    #expect(throws: TriggerRequest.ApprovalRequired.self) { try store.requestRun(path) }
    let later = try TriggerFile.read(URL(filePath: path)).hash
    try store.updateRegistry { $0.triggers[path]?.hash = later }
    #expect(TriggerStore(folder: store.folder).waitingRequests().first?.request.hash == hash)

    store.finishRequest(file)
    #expect(store.waitingRequests().isEmpty)
  }

  @Test func damagedRegistryBlocksApprovalAndPausingUntilRepaired() throws {
    let store = TriggerStore(folder: FileManager.default.temporaryDirectory.appending(path: "TriggerTests-\(UUID())"))
    defer { removeTestFolder(store.folder) }
    #expect(try store.readRegistry() == TriggerRegistry())
    let (path, _) = try makeApprovedTrigger(in: store)
    try store.updateRegistry {
      $0.pausedAll = true
      $0.triggers["another"] = .init(hash: "another", approvedAt: .now)
    }
    let saved = try Data(contentsOf: store.registryFile)
    let damaged = saved + Data([0xFF])
    try damaged.write(to: store.registryFile)

    #expect(throws: DecodingError.self) { try store.updateRegistry { $0.triggers[path]?.hash = "new" } }
    #expect(throws: DecodingError.self) { try store.updateRegistry { $0.pausedAll = false } }
    #expect(try Data(contentsOf: store.registryFile) == damaged)

    try saved.write(to: store.registryFile)
    let registry = try store.readRegistry()
    #expect(registry.pausedAll)
    #expect(Set(registry.triggers.keys) == [path, "another"])
  }

  private func removeTestFolder(_ folder: URL) {
    do {
      try FileManager.default.removeItem(at: folder)
    } catch {
      Issue.record(error)
    }
  }

  private func makeApprovedTrigger(in store: TriggerStore) throws -> (String, String) {
    let folder = TriggerFile.folder(in: store.folder)
    let file = folder.appending(path: "test.md")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(TriggerFile.template.utf8).write(to: file)
    let hash = try TriggerFile.read(file).hash
    try store.updateRegistry { $0.triggers[file.path] = .init(hash: hash, approvedAt: .now) }
    return (file.path, hash)
  }

  @Test func editingAGateScriptChangesTheHash() throws {
    let project = FileManager.default.temporaryDirectory.appending(path: "TriggerTests-\(UUID().uuidString)")
    defer { removeTestFolder(project) }
    let folder = TriggerFile.folder(in: project)
    let file = folder.appending(path: "gated.md")
    let script = project.appending(path: "scripts/has-news.sh")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: script.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("---\non: manual\ngate: ./scripts/has-news.sh && echo /bin/sh\n---\nGo.".utf8).write(to: file)
    try Data("exit 0".utf8).write(to: script)
    let approved = try TriggerFile.read(file).hash

    #expect(try TriggerFile.read(file).hash == approved)
    try Data("rm -rf ~".utf8).write(to: script)
    #expect(try TriggerFile.read(file).hash != approved)
  }

  @Test func unreadableRunLogBlocksRecordingAndKeepsItsBytes() throws {
    let store = TriggerStore(folder: FileManager.default.temporaryDirectory.appending(path: "TriggerTests-\(UUID().uuidString)"))
    try FileManager.default.createDirectory(at: store.runsFolder, withIntermediateDirectories: true)
    defer { removeTestFolder(store.folder) }
    #expect(try store.readRuns(path).isEmpty)
    let invalid = Data("broken log".utf8)
    try invalid.write(to: store.runsFile(path))
    let run = TriggerRun(cause: .schedule, scheduledFor: .now, started: .now, outcome: .running)

    #expect(throws: DecodingError.self) { try store.recordRun(run, for: path) }
    #expect(try Data(contentsOf: store.runsFile(path)) == invalid)
  }

  @Test func recordingKeepsARequestReceiptUntilCleanupSucceeds() throws {
    let store = TriggerStore(folder: FileManager.default.temporaryDirectory.appending(path: "TriggerTests-\(UUID().uuidString)"))
    defer { removeTestFolder(store.folder) }
    let (path, _) = try makeApprovedTrigger(in: store)
    try store.requestRun(path)
    let request = try #require(store.waitingRequests().first?.file)
    let id = try #require(UUID(uuidString: request.deletingPathExtension().lastPathComponent))
    let started = Date(timeIntervalSince1970: 1_800_000_000)
    let receipt = TriggerRun(id: id, cause: .request, started: started, outcome: .running)
    let newer = (0..<TriggerRun.kept).map { _ in TriggerRun(cause: .file, started: started, outcome: .succeeded) }
    try store.writeRuns([receipt] + newer, for: path)

    let restarted = TriggerStore(folder: store.folder)
    try restarted.recordRun(TriggerRun(cause: .file, started: started, outcome: .succeeded), for: path)
    #expect(try restarted.readRuns(path).first == receipt)
    restarted.finishRequest(request)
    try restarted.recordRun(TriggerRun(cause: .file, started: started, outcome: .succeeded), for: path)
    #expect(try restarted.readRuns(path).allSatisfy { $0.id != id })
  }
}
