import Foundation
import Subprocess
import System

let gitExecutable = URL(filePath: "/usr/bin/git")

/// What `git -C directory arguments` prints, up to `limit` bytes, or nil when it exits non-zero. Its stderr is discarded.
/// Throws when git cannot run and when the task is cancelled.
public func git(_ arguments: [String], in directory: URL, limit: Int) async throws -> String? {
  let result = try await run(.path(FilePath(gitExecutable.path)), arguments: Arguments(["-C", directory.path] + arguments), output: .string(limit: limit), error: .discarded)
  guard result.terminationStatus.isSuccess else { return nil }
  return result.standardOutput
}
