import Foundation

/// One reply's tokens, or many added together, split the way the API prices them.
public struct TokenCounts: Codable, Sendable, Equatable {
  public var input = 0
  public var output = 0
  public var cacheRead = 0
  public var write5m = 0
  public var write1h = 0

  public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, write5m: Int = 0, write1h: Int = 0) {
    self.input = input
    self.output = output
    self.cacheRead = cacheRead
    self.write5m = write5m
    self.write1h = write1h
  }

  var context: Int { input + cacheRead + write5m + write1h }
  var inputSide: TokenCounts { TokenCounts(input: input, cacheRead: cacheRead, write5m: write5m, write1h: write1h) }

  mutating func add(_ other: TokenCounts) {
    input += other.input
    output += other.output
    cacheRead += other.cacheRead
    write5m += other.write5m
    write1h += other.write1h
  }

  /// Tokens weighted by what each type costs against an input token of the same model, from the API price list.
  public func weighted(model: String) -> Double {
    let read = model.contains("fable") || model.contains("mythos") ? 0.025 : model.contains("opus-5-5") || model.contains("sonnet-5-5") ? 0.05 : 0.1
    return Double(input) + 5 * Double(output) + read * Double(cacheRead) + 1.25 * Double(write5m) + 2 * Double(write1h)
  }
}

/// Why a reply's tokens count as waste. A reply gets at most one kind, the first that applies in this order.
public enum WasteKind: String, Codable, CodingKeyRepresentable, CaseIterable, Sendable {
  /// A resume after an hour idle that read less than half its context from the cache: its cache writes and uncached input.
  case coldResume
  /// Replies after the third failed tool result in a row, until a call succeeds.
  case retryLoop
  /// Replies after a failed build, test or install run, until one succeeds or the turn ends.
  case failedBuild
  /// The input side of a reply whose context is above 200k tokens.
  case largeContext
}

/// One model's activity in one 5-minute slice of one transcript.
struct Bucket: Codable, Sendable, Equatable {
  static let seconds = 300

  var tokens = TokenCounts()
  var replies = 0
  var workingSeconds: Double = 0
  var waste: [WasteKind: TokenCounts] = [:]
  /// Tokens of replies made after a Skill call in the same turn, by skill.
  var skills: [String: TokenCounts] = [:]

  static func start(_ date: Date) -> Int { Int(date.timeIntervalSince1970) / seconds * seconds }

  mutating func add(_ other: Bucket) {
    tokens.add(other.tokens)
    replies += other.replies
    workingSeconds += other.workingSeconds
    waste.merge(other.waste) { var sum = $0; sum.add($1); return sum }
    skills.merge(other.skills) { var sum = $0; sum.add($1); return sum }
  }
}

/// A main transcript's turn with what its replies spent.
public struct TurnCost: Codable, Sendable, Equatable {
  public var start: Date
  /// The prompt's first line, when a person typed it.
  public var prompt: String?
  public var tokens: [String: TokenCounts] = [:]
}
