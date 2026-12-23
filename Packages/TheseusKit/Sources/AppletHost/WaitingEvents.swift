import Foundation
import TheseusCore

/// The events kept for a Theseus that is starting, oldest first.
struct WaitingEvents {
  /// How long an event the person asked for stays worth delivering.
  static let patience = Duration.seconds(60)
  static let limit = 256

  private var events: [(event: ControlEvent, made: ContinuousClock.Instant)] = []

  /// The applets whose person waits on an event here.
  var askers: Set<String> { Set(events.compactMap(\.event.asked)) }

  mutating func add(_ event: ControlEvent, at now: ContinuousClock.Instant = .now) {
    events.append((event, now))

    // A Theseus that never comes must not leave the list growing with every click and drop.
    if events.count > Self.limit { events.removeFirst() }
  }

  /// Empties the list and returns what is still worth sending. What the person asked for more than a minute ago is dropped, since a
  /// panel that came up now would answer nothing; what happened by itself, such as a dropped file, is kept however old.
  mutating func take(at now: ContinuousClock.Instant = .now) -> [ControlEvent] {
    defer { events = [] }

    return events.filter { $0.event.asked == nil || $0.made.duration(to: now) <= Self.patience }.map(\.event)
  }
}

extension ControlEvent {
  /// The applet whose person asked for this just now, nil for an event that reports what happened by itself.
  var asked: String? {
    switch self {
    case .showPanel(let applet, _), .fixBuild(let applet, _), .approveTrigger(let applet, _): applet
    case .status, .imported: nil
    }
  }
}
