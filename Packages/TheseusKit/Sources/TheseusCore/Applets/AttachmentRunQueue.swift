/// One applet's runs of its `on: attachments` triggers. Imports wait for every trigger approved when they came in, a run takes at most 20
/// of one trigger's waiting attachments, only one run works at a time, and what comes in during a run waits for the next.
public struct AttachmentRunQueue: Equatable, Sendable {
  /// The most attachments one run takes.
  public static let batchSize = 20
  /// How long after the last import the runs start.
  public static let settle: Duration = .seconds(2)

  /// One trigger's attachments, waiting or in a run.
  public struct Run: Equatable, Sendable {
    /// The trigger file's path.
    public var trigger: String
    /// Attachment paths in the applet's folder, such as `attachments/IMG_2031.heic`.
    public var attachments: [String]

    /// Makes a run of `trigger` over `attachments`.
    public init(trigger: String, attachments: [String]) {
      self.trigger = trigger
      self.attachments = attachments
    }
  }

  /// Each trigger's waiting attachments in import order, the trigger whose turn is next first.
  public private(set) var waiting: [Run] = []
  /// The run working now, nil when none is.
  public private(set) var running: Run?

  /// Makes an empty queue.
  public init() {}

  /// Whether nothing waits and no run works.
  public var isIdle: Bool { waiting.isEmpty && running == nil }

  /// New imports for each of `triggers`. An attachment already waiting for a trigger waits once.
  public mutating func add(_ attachments: [String], for triggers: [String]) {
    for trigger in triggers {
      if !waiting.contains(where: { $0.trigger == trigger }) { waiting.append(Run(trigger: trigger, attachments: [])) }

      guard let index = waiting.firstIndex(where: { $0.trigger == trigger }) else { continue }

      var known = Set(waiting[index].attachments)

      waiting[index].attachments += attachments.filter { known.insert($0).inserted }
    }
  }

  /// The next run, when none is working: up to 20 attachments of the first trigger in `approved` with any waiting. A trigger no longer
  /// approved loses what waited for it. A trigger with more left goes behind the others, so each gets its turn.
  public mutating func start(approved: Set<String>) -> Run? {
    guard running == nil else { return nil }

    waiting.removeAll { !approved.contains($0.trigger) || $0.attachments.isEmpty }
    guard !waiting.isEmpty else { return nil }

    var first = waiting.removeFirst()
    let run = Run(trigger: first.trigger, attachments: Array(first.attachments.prefix(Self.batchSize)))

    first.attachments.removeFirst(run.attachments.count)

    if !first.attachments.isEmpty { waiting.append(first) }

    running = run
    return run
  }

  /// The working run ended, however it went.
  public mutating func finish() { running = nil }

  /// A run's prompt: the trigger's text, then each attachment's path and, for an image, its preview's path.
  public static func prompt(_ text: String, attachments: [(path: String, preview: String?)]) -> String {
    let lines = attachments.map { attachment in attachment.preview.map { "- \(attachment.path) (preview: \($0))" } ?? "- \(attachment.path)" }

    return "\(text)\n\nNew attachments:\n\(lines.joined(separator: "\n"))"
  }
}
