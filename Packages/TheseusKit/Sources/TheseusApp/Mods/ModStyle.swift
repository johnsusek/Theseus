import AppKit
import ClaudeEngine
import SwiftUI

/// The colors and lengths of a mod's tree, converted the way Claude Desktop converts them: a number across is that many `ch` of the
/// body font, a number down that many half lines, and step names are fixed points.
@MainActor
enum ModStyle {
  static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
  static let ch = ("0" as NSString).size(withAttributes: [.font: font]).width
  static let line = NSLayoutManager().defaultLineHeight(for: font)

  static let gapSteps: [String: CGFloat] = ["xs": 8, "sm": 12, "md": 16, "lg": 24, "xl": 40]
  static let spaceSteps: [String: CGFloat] = ["xs": 6, "sm": 8, "md": 10, "lg": 14, "xl": 22]
  static let textSizes: [String: CGFloat] = ["xs": 10, "sm": 11, "md": 13, "lg": 15, "xl": 20]

  /// A length across, such as a width or a left padding.
  static func across(_ value: JSONValue?, steps: [String: CGFloat] = spaceSteps) -> CGFloat? {
    if let number = value?.number { return number * ch }

    return value?.string.flatMap { steps[$0] }
  }

  /// A length down, such as a height or a top padding.
  static func down(_ value: JSONValue?, steps: [String: CGFloat] = spaceSteps) -> CGFloat? {
    if let number = value?.number { return number * line / 2 }

    return value?.string.flatMap { steps[$0] }
  }

  /// A fraction of the parent, from a string such as `"50%"`.
  static func percent(_ value: JSONValue?) -> CGFloat? {
    guard let text = value?.string, text.hasSuffix("%"), let number = Double(text.dropLast()) else { return nil }

    return number / 100
  }

  /// `padding` or `margin` with its X, Y and side forms; the side forms win.
  static func edges(_ props: [String: JSONValue], _ name: String) -> EdgeInsets {
    let all = props[name]
    let horizontal = props[name + "X"] ?? all
    let vertical = props[name + "Y"] ?? all

    return EdgeInsets(top: down(props[name + "Top"] ?? vertical) ?? 0, leading: across(props[name + "Left"] ?? horizontal) ?? 0, bottom: down(props[name + "Bottom"] ?? vertical) ?? 0, trailing: across(props[name + "Right"] ?? horizontal) ?? 0)
  }

  private static let theme: [String: NSColor] = [
    "text": .labelColor, "inverseText": .windowBackgroundColor, "inactive": .secondaryLabelColor, "subtle": .tertiaryLabelColor,
    "success": .systemGreen, "error": .systemRed, "warning": .systemOrange, "suggestion": .systemBlue, "remember": .systemBlue, "ide": .systemBlue,
    "claude": .controlAccentColor, "permission": .systemPurple, "merged": .systemPurple, "autoAccept": .systemPurple, "planMode": .systemTeal,
    "promptBorder": .separatorColor, "bashBorder": .separatorColor, "diffAdded": .systemGreen, "diffRemoved": .systemRed
  ]

  private static let ink: [String: NSColor] = [
    "black": .black, "red": .systemRed, "green": .systemGreen, "yellow": .systemYellow, "blue": .systemBlue, "magenta": .systemPink,
    "cyan": .systemCyan, "white": .white, "gray": .systemGray, "grey": .systemGray
  ]

  /// A theme key, an Ink color name, or a CSS color (`#rgb`, `#rrggbb`, `#rrggbbaa`, `rgb(...)`, `rgba(...)`). Nil for anything else.
  static func color(_ value: JSONValue?) -> Color? { value?.string.flatMap(nsColor).map(Color.init(nsColor:)) }

  static func nsColor(_ name: String) -> NSColor? {
    if let color = theme[name] { return color }

    for (suffix, alpha) in [("Dimmed", 0.5), ("Word", 0.3)] where name.hasSuffix(suffix) {
      if let color = theme[String(name.dropLast(suffix.count))] { return color.withAlphaComponent(alpha) }
    }

    if let color = ink[name] ?? (name.hasSuffix("Bright") ? ink[String(name.dropLast(6))] : nil) { return color }

    if name.hasPrefix("#") { return hex(String(name.dropFirst())) }

    guard let open = name.firstIndex(of: "("), name.hasSuffix(")"), ["rgb", "rgba"].contains(name[..<open]) else { return nil }

    let parts = name[name.index(after: open)..<name.index(before: name.endIndex)].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
    guard parts.count >= 3 else { return nil }

    return NSColor(srgbRed: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255, alpha: parts.count > 3 ? parts[3] : 1)
  }

  private static func hex(_ digits: String) -> NSColor? {
    let expanded = digits.count == 3 ? digits.map { "\($0)\($0)" }.joined() : digits
    guard [6, 8].contains(expanded.count), let value = UInt64(expanded, radix: 16) else { return nil }

    let shifted = expanded.count == 8 ? value : value << 8 | 0xFF
    let component = { (shift: UInt64) in CGFloat((shifted >> shift) & 0xFF) / 255 }

    return NSColor(srgbRed: component(24), green: component(16), blue: component(8), alpha: component(0))
  }
}
