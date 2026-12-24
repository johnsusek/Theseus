import Foundation

/// "0.4s" and "9.9s" under ten seconds, then whole units: "42s", "1m 5s", "2h 3m".
public func durationText(_ duration: Duration) -> String {
  let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18

  if seconds < 10 { return String(format: "%.1fs", seconds) }

  let whole = Int(seconds)

  if whole < 60 { return "\(whole)s" }

  if whole < 3600 { return "\(whole / 60)m \(whole % 60)s" }

  return "\(whole / 3600)h \(whole / 60 % 60)m"
}

/// How long a server has run, in whole seconds where `durationText` would count tenths under ten.
public func uptimeText(since started: Date, now: Date) -> String {
  let uptime = max(Int(now.timeIntervalSince(started)), 0)

  return uptime < 10 ? "\(uptime)s" : durationText(.seconds(uptime))
}

extension PreviewServers.Run {
  /// How the server reads under its name in a Servers menu: how long it has run, how it failed, or how long a task took. Nil once stopped.
  public func menuStatus(now: Date) -> String? {
    if isRunning { return String(localized: .serverResultRunning(time: uptimeText(since: started, now: now))) }

    guard let ended, failed || succeeded else { return nil }

    let time = durationText(.seconds(ended.timeIntervalSince(started)))

    if !failed { return String(localized: .serverResultDone(time: time)) }

    return String(localized: exitCode.map { .serverResultExit(code: Int($0), time: time) } ?? .serverResultQuit(time: time))
  }
}

/// A project's servers as the window counts them: how many run, the failures nobody has seen, and one line of status.
@MainActor
public struct ServerActivity {
  /// The project's server runs.
  public var servers: [PreviewServers.Run]

  /// How many servers run now.
  public var runningCount: Int { servers.count(where: \.isRunning) }
  /// Whether any server failed and nobody has seen it yet.
  public var needsAttention: Bool { servers.contains(where: \.needsAttention) }

  /// The servers starting up, else the failures not yet seen. Servers that run say nothing: that is the normal state of a project.
  public var status: String? {
    let starting = servers.filter { $0.isRunning && !$0.isReady }.map(\.name)

    if !starting.isEmpty { return String(localized: .serverStatusStarting(servers: starting.formatted(.list(type: .and)))) }

    let failed = servers.filter(\.needsAttention)

    if failed.count > 1 { return String(localized: .serverStatusQuitMany(count: failed.count)) }

    return failed.first.map { String(localized: .serverStatusQuit(server: $0.name)) }
  }

  /// Counts the given runs.
  public init(servers: [PreviewServers.Run]) {
    self.servers = servers
  }
}
