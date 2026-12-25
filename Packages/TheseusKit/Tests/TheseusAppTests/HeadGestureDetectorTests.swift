import Foundation
import Testing
@testable import TheseusApp

struct HeadGestureDetectorTests {
  /// The gestures found in 25 samples a second of a head that rests for `rest` seconds and then makes the strokes, each a signed
  /// angle in degrees covered in `length` seconds, with both axes' strokes side by side.
  private func gestures(pitch: [Double] = [], yaw: [Double] = [], length: Double = 0.24, rest: Double = 1.2, yawStart: Double = 0) -> [HeadGesture] {
    read(pitch: pitch, yaw: yaw, length: length, rest: rest, yawStart: yawStart).gestures
  }

  /// The gestures found, as `gestures` makes them, and each change of the gesture started.
  private func read(pitch: [Double] = [], yaw: [Double] = [], length: Double = 0.24, rest: Double = 1.2, yawStart: Double = 0) -> (gestures: [HeadGesture], started: [HeadGesture?]) {
    let step = 0.04
    let strokeSteps = (length / step).rounded()
    let restSteps = (rest / step).rounded()
    var detector = HeadGestureDetector()
    var found: [HeadGesture] = []
    var started: [HeadGesture?] = []

    for index in 0...Int(restSteps + Double(max(pitch.count, yaw.count)) * strokeSteps) + 15 {
      let strokes = (Double(index) - restSteps) / strokeSteps
      let turned = yawStart * .pi / 180 + angle(of: yaw, after: strokes)
      let sample = HeadGestureDetector.Sample(time: 100 + Double(index) * step, pitch: angle(of: pitch, after: strokes), yaw: atan2(sin(turned), cos(turned)))

      if let gesture = detector.take(sample) { found.append(gesture) }

      if detector.started != (started.last ?? nil) { started.append(detector.started) }
    }

    return (found, started)
  }

  /// Where an axis stands in radians after the time of `strokes` strokes, easing in and out of each.
  private func angle(of sizes: [Double], after strokes: Double) -> Double {
    let done = min(max(Int(strokes.rounded(.down)), 0), sizes.count)
    let part = done < sizes.count && strokes > 0 ? sizes[done] * (1 - cos(.pi * (strokes - Double(done)))) / 2 : 0
    return (sizes.prefix(done).reduce(0, +) + part) * .pi / 180
  }

  @Test func twoNodsAreANod() {
    #expect(gestures(pitch: [-12, 12, -12, 12]) == [.nod])
  }

  @Test func twoShakesAreAShake() {
    #expect(gestures(yaw: [-15, 30, -30, 15]) == [.shake])
  }

  @Test func aShakeAcrossTheYawSeamIsAShake() {
    #expect(gestures(yaw: [-15, 30, -30, 15], yawStart: 175) == [.shake])
  }

  @Test func oneNodIsNoGesture() {
    #expect(gestures(pitch: [-12, 12]).isEmpty)
    #expect(gestures(pitch: [-12, 12, -12]).isEmpty)
  }

  @Test func slightOrSlowNodsAreNoGesture() {
    #expect(gestures(pitch: [-5, 5, -5, 5]).isEmpty)
    #expect(gestures(pitch: [-12, 12, -12, 12], length: 0.8).isEmpty)
  }

  @Test func aNodWhileTurningIsNoGesture() {
    #expect(gestures(pitch: [-12, 12, -12, 12], yaw: [-15, 30, -30, 15]).isEmpty)
  }

  @Test func aNodUnderWayAtTheFirstSampleIsNoGesture() {
    #expect(gestures(pitch: [-12, 12, -12, 12], rest: 0.2).isEmpty)
    #expect(gestures(pitch: Array(repeating: [-12, 12], count: 8).flatMap(\.self), rest: 0.2).isEmpty)
  }

  @Test func aNodOnceTheHeadRestsAgainIsANod() {
    #expect(gestures(pitch: [-20, 0, 0, 0, 0, 0, -12, 12, -12, 12], rest: 0.2) == [.nod])
    #expect(gestures(pitch: [-20, 0, 0, -12, 12, -12, 12], rest: 0.2).isEmpty)
  }

  @Test func noddingOnAnswersOnce() {
    #expect(gestures(pitch: [-12, 12, -12, 12, -12, 12, -12, 12]) == [.nod])
    #expect(gestures(pitch: Array(repeating: [-12, 12], count: 8).flatMap(\.self)) == [.nod])
  }

  @Test func oneNodOrShakeStartsAGestureUntilThePauseEnds() {
    #expect(read(pitch: [-12, 12]).started == [.nod, nil])
    #expect(read(yaw: [-15, 30]).started == [.shake, nil])
  }

  @Test func halfANodStartsNothing() {
    #expect(read(pitch: [-12]).started.isEmpty)
    #expect(read(pitch: [-12, 12], yaw: [-15, 30]).started.isEmpty)
  }

  @Test func aSlightMoveAfterThePauseStartsNothingAgain() {
    #expect(read(pitch: [-12, 12, 0, 0, 0, -6]).started == [.nod, nil])
  }

  @Test func aGestureStaysStartedUntilItEnds() {
    #expect(read(pitch: [-12, 12, -12, 12]).started == [.nod, nil])
  }

  @Test func aJumpingYawIsNoGesture() {
    #expect(gestures(yaw: [-60, 60, -60, 60], length: 0.04).isEmpty)
  }
}
