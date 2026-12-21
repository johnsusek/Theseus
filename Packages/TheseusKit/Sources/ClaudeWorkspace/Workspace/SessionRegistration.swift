import Foundation

/// A live CLI process's registration under the sessions directory.
package struct SessionRegistration: Decodable, Sendable {
  let pid: Int32
  let sessionId: String
  let status: String?
  let entrypoint: String?
  /// Milliseconds since 1970.
  let startedAt: Double?

  var owner: SessionOwner { SessionOwner(pid: pid, status: status ?? "idle", entrypoint: entrypoint) }

  @concurrent
  package static func read(in directory: URL) async -> [SessionRegistration] {
    let files: [URL]

    do {
      files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    } catch CocoaError.fileReadNoSuchFile {
      return []
    } catch {
      log.error("Sessions \(directory.path, privacy: .public) not listed: \(error.localizedDescription, privacy: .public)")
      return []
    }

    return files.filter { $0.pathExtension == "json" }.compactMap { file in
      let registration: SessionRegistration

      // The CLI can be partway through writing this file or remove it as it exits.
      do {
        registration = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
      } catch {
        return nil
      }

      guard registration.pid > 0, kill(registration.pid, 0) == 0 || errno == EPERM else { return nil }

      if let started = startTime(of: registration.pid), !registration.matches(started) { return nil }

      return registration
    }
  }

  /// A crashed CLI's registration can outlive its pid and be read after the pid was reused.
  func matches(_ started: Date) -> Bool {
    guard let startedAt else { return true }

    return started.timeIntervalSince1970 * 1000 <= startedAt + 2000
  }

  /// When the process with `pid` started, or nil when it cannot be read.
  static func startTime(of pid: Int32) -> Date? {
    guard let start = kernelRecord(of: pid)?.kp_proc.p_un.__p_starttime else { return nil }

    return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1_000_000)
  }
}

/// The kernel's record of the process with `pid`, nil when it cannot be read.
func kernelRecord(of pid: Int32) -> kinfo_proc? {
  var info = kinfo_proc()
  var size = MemoryLayout<kinfo_proc>.stride
  var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
  guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return nil }

  return info
}
