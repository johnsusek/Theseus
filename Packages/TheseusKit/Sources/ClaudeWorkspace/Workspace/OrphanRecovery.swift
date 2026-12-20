import Foundation

package enum OrphanRecovery {
  /// A CLI this app launched, saved so a later launch can stop it after a crash or force quit.
  struct Launch: Codable, Equatable {
    let pid: Int32
    /// Seconds since 1970, from `SessionRegistration.startTime(of:)`, so a reused pid never matches.
    let started: Double
  }

  /// Stops the CLIs a previous launch left behind and reports the sessions whose turns were interrupted.
  /// Only CLIs recorded in `launchesURL` as this app's children are stopped; a `claude` a conversation started itself is never one.
  @concurrent
  package static func recover(_ registrations: [SessionRegistration], launchesURL: URL) async -> (remaining: [SessionRegistration], cutOff: [String]) {
    let saved = readLaunches(launchesURL)
    var launches: [Launch] = []
    var remaining: [SessionRegistration] = []
    var cutOff: [String] = []

    for registration in registrations {
      let pid = registration.pid
      guard let started = SessionRegistration.startTime(of: pid), registration.matches(started) else {
        remaining.append(registration)
        continue
      }

      let launch = Launch(pid: pid, started: started.timeIntervalSince1970)
      let parent = parentPid(of: pid)

      if parent == getpid() { launches.append(launch) }

      guard !Task.isCancelled, parent == 1, saved.contains(launch) else {
        remaining.append(registration)
        continue
      }

      guard await stop(pid, started: started) else {
        launches.append(launch)
        remaining.append(registration)
        continue
      }

      if registration.owner.isBusy { cutOff.append(registration.sessionId) }
    }

    if launches != saved { writeLaunches(launches, to: launchesURL) }

    return (remaining, cutOff)
  }

  private static func parentPid(of pid: Int32) -> Int32? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }

    return info.kp_eproc.e_ppid
  }

  static func readLaunches(_ url: URL) -> [Launch] {
    do {
      return try JSONDecoder().decode([Launch].self, from: Data(contentsOf: url))
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Launched CLIs not read: \(error.localizedDescription, privacy: .public)")
      return []
    }
  }

  private static func writeLaunches(_ launches: [Launch], to url: URL) {
    do {
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(launches).write(to: url, options: .atomic)
    } catch {
      log.error("Launched CLIs not saved: \(error.localizedDescription, privacy: .public)")
    }
  }

  /// Sends SIGTERM, then SIGKILL after three seconds if the same process is still alive. False when it may still be running.
  private static func stop(_ pid: Int32, started: Date) async -> Bool {
    guard SessionRegistration.startTime(of: pid) == started, kill(pid, SIGTERM) == 0 else { return false }

    for _ in 0..<30 {
      guard SessionRegistration.startTime(of: pid) == started else { return true }

      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return false
      }
    }

    kill(pid, SIGKILL)

    while SessionRegistration.startTime(of: pid) == started {
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return false
      }
    }

    return true
  }
}
