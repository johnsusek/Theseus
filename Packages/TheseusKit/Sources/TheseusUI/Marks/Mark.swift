import AppKit

/// A status symbol as every list and the transcript draw it: hierarchical in its tint, with an optional variable value drawn as color
/// or as a filling ring, and a motion that Reduce Motion stills.
package struct Mark: Equatable {
  package enum Motion {
    /// Variable Color, iterative: once without end, or once every two seconds.
    case still, continuous, periodic
    /// Variable Color, cumulative, without end.
    case cumulative
  }

  /// The size of a status dot.
  package static let dotSize = 7.0

  package var symbol: String
  package var tint: NSColor
  package var value: Double?
  package var draws: Bool
  package var motion: Motion
  package var size: Double
  package var label: String?
  /// A picture shown in place of the symbol, such as an applet's icon.
  package var picture: NSImage?

  package init(symbol: String, tint: NSColor = .secondaryLabelColor, value: Double? = nil, draws: Bool = false, motion: Motion = .still, size: Double = 13.0, label: String? = nil) {
    self.symbol = symbol
    self.tint = tint
    self.value = value
    self.draws = draws
    self.motion = motion
    self.size = size
    self.label = label
  }

  /// A dot, such as an unread session's or a changed file's.
  package static func dot(_ tint: NSColor, label: String?) -> Mark { Mark(symbol: "circle.fill", tint: tint, size: dotSize, label: label) }

  /// A picture in place of a symbol, drawn at its own size.
  package init(picture: NSImage, label: String?) {
    self.init(symbol: "", label: label)
    self.picture = picture
  }

  package var image: NSImage? {
    if let picture { return picture }

    let configuration = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(NSImage.SymbolConfiguration(hierarchicalColor: tint)).applying(NSImage.SymbolConfiguration(variableValueMode: draws ? .draw : .color))
    let image = value.map { NSImage(systemSymbolName: symbol, variableValue: $0, accessibilityDescription: label) } ?? NSImage(systemSymbolName: symbol, accessibilityDescription: label)
    return image?.withSymbolConfiguration(configuration)
  }
}

/// Shows a mark, or nothing for nil.
package final class MarkView: NSImageView {
  private var mark: Mark?

  package init(_ mark: Mark? = nil) {
    super.init(frame: .zero)
    imageScaling = .scaleNone
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
    show(mark)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("MarkView is built in code") }

  package func show(_ mark: Mark?) {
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
