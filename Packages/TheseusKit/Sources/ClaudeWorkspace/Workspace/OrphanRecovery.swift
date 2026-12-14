import Foundation

package enum OrphanRecovery {
  /// Marks the CLIs this app launches so a later launch can find them after a crash or force quit.
  static let hostMarker = (key: "THESEUS_HOST", value: "1")

  /// Stops the CLIs a previous launch left behind and reports the sessions whose turns were interrupted.
  @concurrent
  package static func recover(_ registrations: [SessionRegistration]) async -> (remaining: [SessionRegistration], cutOff: [String]) {
    var remaining: [SessionRegistration] = []
    var cutOff: [String] = []

    for registration in registrations {
      let pid = registration.pid
      guard !Task.isCancelled, let started = SessionRegistration.startTime(of: pid), registration.matches(started), isLeftover(pid) else {
        remaining.append(registration)
        continue
      }

      guard await stop(pid, started: started) else { continue }

      if registration.owner.isBusy { cutOff.append(registration.sessionId) }
    }

    return (remaining, cutOff)
  }

  /// Whether `pid` is a CLI this app launched whose app is gone, which leaves launchd as its parent.
  private static func isLeftover(_ pid: Int32) -> Bool {
    var info = kinfo_proc()
    var infoSize = MemoryLayout<kinfo_proc>.stride
    var infoMib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&infoMib, u_int(infoMib.count), &info, &infoSize, nil, 0) == 0, infoSize > 0, info.kp_eproc.e_ppid == 1 else { return false }

    // The arguments buffer ends with the environment, one NUL-terminated `KEY=value` string each.
    var mib: [Int32] = [CTL_KERN, KERN_PROCARGS2, pid]
    var size = 0
    guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return false }

    var buffer = [UInt8](repeating: 0, count: size)
    guard sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0) == 0 else { return false }

    let marker = Array("\(hostMarker.key)=\(hostMarker.value)".utf8)
    return buffer[..<size].split(separator: 0).contains { $0.elementsEqual(marker) }
  }

  /// Sends SIGTERM, then SIGKILL after three seconds if the same process is still alive.
  private static func stop(_ pid: Int32, started: Date) async -> Bool {
    guard SessionRegistration.startTime(of: pid) == started, kill(pid, SIGTERM) == 0 else { return false }

    for _ in 0..<30 {
      guard SessionRegistration.startTime(of: pid) == started else { return true }

      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return true
      }
    }

    guard !Task.isCancelled, SessionRegistration.startTime(of: pid) == started else { return true }

    kill(pid, SIGKILL)

    while SessionRegistration.startTime(of: pid) == started {
      do {
        try await Task.sleep(for: .milliseconds(100))
      } catch {
        return true
      }
    }

    return true
  }
}
