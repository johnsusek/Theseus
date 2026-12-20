import ClaudeEngine
import Foundation

/// The last turn's recap, with a question and reply buttons. It goes away once anything is sent, as the desktop app's does.
public struct NextStep: Codable, Equatable, Sendable {
  public var recap: String
  public var ask: String?
  public var actions: [String]

  /// A question with buttons, which a sidebar row can answer.
  public var isAnswerable: Bool { ask != nil && !actions.isEmpty }

  public init(input: JSONValue) {
    recap = input["recap"]?.string ?? ""
    ask = input["ask"]?.string.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    // The desktop app's actions are objects with a label, or with one of its own actions, which a button sends by name.
    // Archiving and starting a session are not replies, so they get no button.
    actions = Array((input["actions"]?.array ?? []).compactMap { $0.string ?? $0["label"]?.string ?? $0["action"]?.string.flatMap { appActions[$0] } }.prefix(2))
  }
}

/// The desktop app's `wrap_up` actions that a reply can carry out, by the label its buttons show.
private let appActions = ["commit": "Commit changes", "create_pr": "Create PR", "merge": "Merge PR", "fix_ci": "Fix CI", "address_comments": "Address comments", "resolve_conflicts": "Resolve conflicts", "verify": "Verify"]
