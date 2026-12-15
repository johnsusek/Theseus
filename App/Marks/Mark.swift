import AppKit

/// A status symbol as every list and the transcript draw it: hierarchical in its tint, with an optional variable value drawn as color
/// or as a filling ring, and a motion that Reduce Motion stills.
struct Mark: Equatable {
  enum Motion {
    /// Variable Color, iterative: once without end, or once every two seconds.
    case still, continuous, periodic
    /// Variable Color, cumulative, without end.
    case cumulative
  }

  /// The size of a status dot.
  static let dotSize = 7.0

  var symbol: String
  var tint = NSColor.secondaryLabelColor
  var value: Double?
  var draws = false
  var motion = Motion.still
  var size = 13.0
  var label: String?

  /// A dot, such as an unread session's or a changed file's.
  static func dot(_ tint: NSColor, label: String?) -> Mark { Mark(symbol: "circle.fill", tint: tint, size: dotSize, label: label) }

  var image: NSImage? {
    let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(NSImage.SymbolConfiguration(hierarchicalColor: tint)).applying(NSImage.SymbolConfiguration(variableValueMode: draws ? .draw : .color))
    let image = value.map { NSImage(systemSymbolName: symbol, variableValue: $0, accessibilityDescription: label) } ?? NSImage(systemSymbolName: symbol, accessibilityDescription: label)
    return image?.withSymbolConfiguration(configuration)
  }
}

/// Shows a mark, or nothing for nil.
final class MarkView: NSImageView {
  private var mark: Mark?

  init(_ mark: Mark? = nil) {
    super.init(frame: .zero)
    imageScaling = .scaleNone
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    show(mark)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("MarkView is built in code") }

  func show(_ mark: Mark?) {
    let old = self.mark
    self.mark = mark
    isHidden = mark == nil
    toolTip = mark?.label
    setAccessibilityLabel(mark?.label)

    guard let mark else { return removeAllSymbolEffects() }

    var look = mark
    look.label = old?.label

    // Lists refresh their rows many times a second, and setting the image again while an effect runs flashes it magenta.
    if look == old { return }

    let restarts = old.map { $0.symbol != mark.symbol || $0.tint != mark.tint || $0.motion != mark.motion || $0.size != mark.size } ?? true

    if restarts { removeAllSymbolEffects() }

    image = mark.image

    guard restarts, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }

    let iterative = VariableColorSymbolEffect.variableColor.iterative.dimInactiveLayers.nonReversing

    switch mark.motion {
    case .still: break
    case .continuous: addSymbolEffect(iterative, options: .repeat(.continuous))
    case .periodic: addSymbolEffect(iterative, options: .repeat(.periodic(delay: 2)))
    case .cumulative: addSymbolEffect(.variableColor.cumulative.dimInactiveLayers.nonReversing, options: .repeat(.continuous))
    }
  }
}
