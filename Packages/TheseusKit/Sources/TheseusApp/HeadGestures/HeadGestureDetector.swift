import Foundation

private let degree = Double.pi / 180

/// What a head movement answers a permission card with.
enum HeadGesture: Equatable {
  case nod, shake
}

/// Finds a double nod or a double shake in the head's attitude as headphones report it. A gesture is four quick strokes in turn on
/// one axis, down-up-down-up or left-right-left-right, so a single nod, a glance aside and a slow change of posture are none. The first
/// two strokes start the gesture, which `started` reports while the next stroke can still follow.
struct HeadGestureDetector {
  /// The head's attitude in radians at `time`. Only the changes between samples are read, so any reference frame does.
  struct Sample {
    var time: TimeInterval
    var pitch: Double
    var yaw: Double
  }

  /// How far each stroke of a nod travels at least, and each stroke of a shake. People shake wider than they nod.
  static let nodSize = 8 * degree
  static let shakeSize = 10 * degree
  /// A stroke moves at least this fast, in radians a second, which a drifting posture never does.
  static let strokeRate = 25 * degree
  /// No neck turns faster than this, but a yaw that recenters does.
  static let jumpRate = 720 * degree
  static let strokeCount = 4
  /// The longest a stroke lasts, and the longest wait between two.
  static let strokeLength = 0.6
  static let pause = 0.3
  /// A stroke outlasts slow samples for this long, since a turnaround passes through stillness.
  static let lull = 0.1
  /// Samples further apart than this lost the movement between them.
  static let gap = 0.3
  /// How long the head makes no stroke before anything is read, from the first sample and again after a gesture, so nodding under way
  /// when a card appears is no answer to it however long it goes on.
  static let settle = 1.0

  /// One axis of the head's movement, cut into strokes.
  private struct Axis {
    /// A run of fast samples in one direction, with the angle it covered, signed.
    struct Stroke {
      var start: TimeInterval
      var end: TimeInterval
      var size: Double
    }

    /// The least a stroke covers to count.
    let size: Double
    /// The stroke under way.
    private var open: Stroke?
    /// The latest strokes that counted, oldest first.
    private(set) var strokes: [Stroke] = []

    /// Whether the latest strokes took turns closely enough to be one gesture.
    var isGesture: Bool {
      guard strokes.count == strokeCount else { return false }

      return zip(strokes, strokes.dropFirst()).allSatisfy { earlier, later in (earlier.size > 0) != (later.size > 0) && later.start - earlier.end <= pause }
    }

    init(size: Double) { self.size = size }

    /// The latest strokes that took turns closely enough to begin one gesture, with the stroke under way once it is big enough, while
    /// the next stroke can still follow: the last of them is under way or ended at most a pause before `time`, or a smaller stroke under
    /// way turned back from it within a pause.
    func run(at time: TimeInterval) -> [Stroke] {
      let counted = strokes + [open].compactMap(\.self).filter { abs($0.size) >= size }
      guard let latest = counted.last else { return [] }

      let isTurning = open.map { ($0.size > 0) != (latest.size > 0) && $0.start - latest.end <= pause } == true
      guard isTurning || time - latest.end <= pause else { return [] }

      let turns = zip(counted, counted.dropFirst()).reversed().prefix { earlier, later in (earlier.size > 0) != (later.size > 0) && later.start - earlier.end <= pause }.count
      return Array(counted.suffix(turns + 1))
    }

    /// Whether a stroke that counts ended at `time` or later, the one under way included.
    func moved(since time: TimeInterval) -> Bool {
      (strokes + [open].compactMap(\.self)).contains { abs($0.size) >= size && $0.end >= time }
    }

    mutating func take(_ change: Double, from start: TimeInterval, to end: TimeInterval) {
      let isFast = abs(change) >= strokeRate * (end - start)

      if var stroke = open {
        if isFast, (change > 0) == (stroke.size > 0) {
          stroke.end = end
          stroke.size += change
          open = stroke
          return
        }

        if !isFast, end - stroke.end <= lull { return }

        if abs(stroke.size) >= size, stroke.end - stroke.start <= strokeLength { strokes = Array((strokes + [stroke]).suffix(strokeCount)) }
      }

      open = isFast ? Stroke(start: start, end: end, size: change) : nil
    }

    mutating func forget() {
      open = nil
      strokes = []
    }
  }

  private var pitch = Axis(size: HeadGestureDetector.nodSize)
  private var yaw = Axis(size: HeadGestureDetector.shakeSize)
  private var last: Sample?
  /// The time reading starts, or starts again after a gesture. A stroke before it puts it off.
  private var readsFrom: TimeInterval?
  /// The gesture under way as of the latest sample, once one nod or one shake of it is done.
  private(set) var started: HeadGesture?

  /// Takes the next sample and returns the gesture it completes.
  mutating func take(_ sample: Sample) -> HeadGesture? {
    defer { last = sample }
    started = nil
    let start = readsFrom ?? sample.time + Self.settle
    readsFrom = start
    guard let last, sample.time > last.time else { return nil }

    let elapsed = sample.time - last.time
    // A yaw of 179 degrees is two degrees from one of -179.
    let changes = [sample.pitch - last.pitch, sample.yaw - last.yaw].map { atan2(sin($0), cos($0)) }

    if elapsed > Self.gap || changes.contains(where: { abs($0) > Self.jumpRate * elapsed }) {
      pitch.forget()
      yaw.forget()
      return nil
    }

    pitch.take(changes[0], from: last.time, to: sample.time)
    yaw.take(changes[1], from: last.time, to: sample.time)

    // A stroke before reading starts answers nothing and puts the start off.
    if sample.time < start {
      guard pitch.moved(since: last.time) || yaw.moved(since: last.time) else { return nil }

      pitch.forget()
      yaw.forget()
      readsFrom = sample.time + Self.settle
      return nil
    }

    // A nod with a turn in it, or a shake with a nod in it, is neither.
    let isNod = pitch.isGesture && !yaw.moved(since: pitch.strokes[0].start)
    let isShake = yaw.isGesture && !pitch.moved(since: yaw.strokes[0].start)
    guard pitch.isGesture || yaw.isGesture else {
      let half = Self.strokeCount / 2
      let nods = pitch.run(at: sample.time)
      let shakes = yaw.run(at: sample.time)

      if nods.count >= half, !yaw.moved(since: nods[0].start) {
        started = .nod
      } else if shakes.count >= half, !pitch.moved(since: shakes[0].start) {
        started = .shake
      }

      return nil
    }

    pitch.forget()
    yaw.forget()
    guard isNod || isShake else { return nil }

    readsFrom = sample.time + Self.settle
    return isNod ? .nod : .shake
  }
}
