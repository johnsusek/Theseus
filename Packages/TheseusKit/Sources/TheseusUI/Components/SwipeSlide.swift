import AppKit

/// A view sliding under a two-finger swipe. It gets an opaque background and a shadow for the swipe, since what it slides over would
/// show through a view that draws none, and moves by its layer's transform, since a web view whose frame moves keeps drawing where it
/// was until the gesture ends.
@MainActor package struct SwipeSlide {
  package let view: NSView
  private let background: CGColor?

  package init(_ view: NSView) {
    view.wantsLayer = true
    self.view = view
    background = view.layer?.backgroundColor
    guard let layer = view.layer else { return }

    view.effectiveAppearance.performAsCurrentDrawingAppearance { layer.backgroundColor = NSColor.windowBackgroundColor.cgColor }
    layer.shadowColor = .black
    layer.shadowOpacity = 0.25
    layer.shadowRadius = 4
    layer.shadowOffset = .zero
    layer.shadowPath = CGPath(rect: layer.bounds, transform: nil)
  }

  /// Puts the view `offset` points to the right of its place.
  package func move(by offset: CGFloat) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    view.layer?.setAffineTransform(CGAffineTransform(translationX: offset, y: 0))
    CATransaction.commit()
  }

  package func end() {
    guard let layer = view.layer else { return }

    layer.setAffineTransform(.identity)
    layer.backgroundColor = background
    layer.shadowOpacity = 0
    layer.shadowPath = nil
  }
}
