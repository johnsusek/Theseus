import AppKit

/// One picture flying between the transcript and the Gallery's grid. One that starts or ends off the transcript's edge fades on
/// that end.
struct GalleryFlight {
  var image: NSImage
  var from: CGRect
  var to: CGRect
  var fadesIn = false
  var fadesOut = false
}

/// Flies pictures over `host` on springs, each a little after the one before, in a layer of their own that goes when the last lands.
@MainActor
func fly(_ flights: [GalleryFlight], over host: NSView, completion: @escaping () -> Void) {
  guard !flights.isEmpty, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return completion() }

  let overlay = NSView(frame: host.bounds)
  overlay.wantsLayer = true
  overlay.autoresizingMask = [.width, .height]
  host.addSubview(overlay, positioned: .above, relativeTo: nil)
  let now = CACurrentMediaTime()

  CATransaction.begin()
  CATransaction.setCompletionBlock {
    MainActor.assumeIsolated {
      overlay.removeFromSuperview()
      completion()
    }
  }

  for (index, flight) in flights.enumerated() {
    let layer = CALayer()
    let from = overlay.convert(flight.from, from: host)
    let to = overlay.convert(flight.to, from: host)
    let delay = min(Double(index) * 0.012, 0.18)

    layer.contents = flight.image
    layer.contentsGravity = .resizeAspectFill
    layer.masksToBounds = true
    layer.cornerRadius = 4
    layer.frame = to
    layer.opacity = flight.fadesOut ? 0 : 1
    overlay.layer?.addSublayer(layer)

    let animations: [(String, Any)] = [("position", NSValue(point: NSPoint(x: from.midX, y: from.midY))), ("bounds.size", NSValue(size: from.size))]

    for (keyPath, value) in animations {
      let spring = CASpringAnimation(perceptualDuration: 0.5, bounce: 0.12)
      spring.keyPath = keyPath
      spring.fromValue = value
      spring.duration = spring.settlingDuration
      spring.beginTime = now + delay
      spring.fillMode = .backwards
      layer.add(spring, forKey: keyPath)
    }

    if flight.fadesIn || flight.fadesOut {
      let fade = CABasicAnimation(keyPath: "opacity")
      fade.fromValue = flight.fadesIn ? 0 : 1
      fade.toValue = flight.fadesIn ? 1 : 0
      fade.duration = 0.35
      fade.beginTime = now + delay + (flight.fadesOut ? 0.15 : 0)
      fade.fillMode = .backwards
      layer.add(fade, forKey: "opacity")
    }
  }

  CATransaction.commit()
}
