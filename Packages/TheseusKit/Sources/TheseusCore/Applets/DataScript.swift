import ClaudeEngine
import Foundation
import Subprocess

/// Runs an applet's data scripts: a JavaScript function body over a collection's records, in `jsc` under `sandbox-exec` with no network and
/// no file access. It only computes; writing the changes is the caller's job.
public enum DataScript {
  /// How long a script may run before it is stopped.
  public static let timeLimit: Duration = .seconds(10)
  /// The most bytes of JSON a query may return, 100 KB.
  public static let resultLimit = 100 << 10
  static let outputLimit = 64 << 20
  static let marker = "\u{1}"

  static let jsc = "/System/Library/Frameworks/JavaScriptCore.framework/Versions/Current/Helpers/jsc"

  /// The sandbox every script runs in: reads of the system only, no writes, no network.
  static let profile = """
    (version 1)
    (deny default)
    (import "system.sb")
    (allow process-exec)
    (allow sysctl-read)
    (allow file-read-metadata)
    (allow file-read* (subpath "/System") (subpath "/usr") (subpath "/private/var/db") (subpath "/dev"))
    (deny file-read* (subpath "/private/etc"))
    (deny network*)
    """

  /// What an update script changed: the records it returned, the ids it deleted and how many it left alone.
  public struct Update: Equatable, Sendable {
    /// The records the script returned changed, in record order.
    public var changed: [JSONValue] = []
    /// The ids of the records the script deleted.
    public var deleted: [String] = []
    /// How many records the script kept or returned unchanged.
    public var unchanged = 0
  }

  /// The result of `body`, a function body taking `records`, as JSON.
  public static func query(_ body: String, over records: [JSONValue]) async throws -> String {
    let source = """
      var fn = new Function("records", \(try literal(body)));
      var out = JSON.stringify(fn(JSON.parse(readline())));
      print("\(marker)" + (out === undefined ? "null" : out));
      """

    let result = try await run(source, records: records)

    guard result.utf8.count <= resultLimit else { throw ToolFailure("The result is over \(resultLimit >> 10) KB. Return less.") }

    return result
  }

  /// Runs `body`, a function body taking one `record`, over every record. It returns the changed record, `null` to delete it, or nothing
  /// to keep it; any other result, or a changed id, is an error and nothing is reported.
  public static func update(_ body: String, over records: [JSONValue]) async throws -> Update {
    let source = """
      var fn = new Function("record", \(try literal(body)));
      var results = JSON.parse(readline()).map(function (record) {
        var result = fn(record);
        if (result === undefined) return ["keep"];
        if (result === null) return ["delete"];
        return ["set", result];
      });
      print("\(marker)" + JSON.stringify(results));
      """

    let results = try JSONDecoder().decode([[JSONValue]].self, from: Data(try await run(source, records: records).utf8))
    var update = Update()

    guard results.count == records.count else { throw ToolFailure("The script returned \(results.count) results for \(records.count) records.") }

    for (record, result) in zip(records, results) {
      guard case .object(let fields) = record, case .string(let id)? = fields["id"] else { throw ToolFailure("A record has no id.") }

      switch result.first {
      case .string("delete"): update.deleted.append(id)
      case .string("set"):
        guard result.count == 2, case .object(let changed) = result[1] else { throw ToolFailure("The script returned something other than a record for \(id).") }
        guard case .string(id)? = changed["id"] else { throw ToolFailure("The script changed the id of \(id).") }

        if result[1] == record { update.unchanged += 1 } else { update.changed.append(result[1]) }
      default: update.unchanged += 1
      }
    }

    return update
  }

  private static func literal(_ text: String) throws -> String { String(decoding: try JSONEncoder().encode(text), as: UTF8.self) }

  /// The JSON a script printed after the marker, or why it failed.
  private static func run(_ source: String, records: [JSONValue]) async throws -> String {
    let input = try JSONEncoder().encode(records) + Data("\n".utf8)
    let arguments = ["-p", profile, jsc, "-e", source]

    let finished = try await withThrowingTaskGroup { group in
      group.addTask {
        try await Subprocess.run(.path("/usr/bin/sandbox-exec"), arguments: Arguments(arguments), environment: .custom([:]), input: .array([UInt8](input)), output: .string(limit: outputLimit), error: .string(limit: 1 << 16))
      }
      group.addTask {
        try await Task.sleep(for: timeLimit)
        throw ToolFailure("The script ran past \(timeLimit.components.seconds) seconds and was stopped.")
      }

      // The first to finish wins; cancelling the other stops the process or the timer.
      defer { group.cancelAll() }

      return try await group.next()!
    }

    guard finished.terminationStatus.isSuccess else {
      // jsc prints an uncaught exception to standard output.
      let printed = (finished.standardError + finished.standardOutput).trimmingCharacters(in: .whitespacesAndNewlines)
      throw ToolFailure(printed.isEmpty ? "The script failed." : String(printed.prefix(1000)))
    }

    guard let range = finished.standardOutput.range(of: marker, options: .backwards) else { throw ToolFailure("The script returned no result.") }

    return String(finished.standardOutput[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
