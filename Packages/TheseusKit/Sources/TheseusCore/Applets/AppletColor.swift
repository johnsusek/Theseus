import Foundation

/// A color in an applet's icon: one of the system's standard colors by name, white, black or `#RRGGBB`.
public enum AppletColor: Hashable, Sendable {
  case system(SystemName)
  case rgb(red: Double, green: Double, blue: Double)

  public enum SystemName: String, CaseIterable, Sendable {
    case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray
  }

  /// Every name `init` takes, for problem reports and docs.
  public static let names = SystemName.allCases.map(\.rawValue) + ["white", "black"]
  /// The tile of an icon whose manifest gives no background.
  public static let standard = AppletColor.system(.blue)

  public init?(_ text: String) {
    if let name = SystemName(rawValue: text) {
      self = .system(name)
      return
    }

    switch text {
    case "white": self = .rgb(red: 1, green: 1, blue: 1)
    case "black": self = .rgb(red: 0, green: 0, blue: 0)
    default:
      // UInt32(_:radix:) alone takes a leading sign, so "#+12345" would pass.
      let digits = text.utf8.dropFirst()
      guard text.utf8.count == 7, text.hasPrefix("#"), digits.allSatisfy({ Character(UnicodeScalar($0)).isHexDigit }), let value = UInt32(text.dropFirst(), radix: 16) else { return nil }

      self = .rgb(red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }
  }
}
