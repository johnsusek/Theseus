import Foundation

/// The colors an app's icon tile may take, named as the system's standard colors; `artifact.json`'s `tint` is one of these names.
public enum AppTint: String, CaseIterable, Sendable {
  case red, orange, yellow, green, mint, teal, cyan, blue, indigo, purple, pink, brown, gray

  /// The tint of an icon whose manifest has a symbol and no tint.
  public static let standard = AppTint.blue
  /// The symbol of an icon whose manifest has a tint and no symbol.
  public static let standardSymbol = "app.fill"
}
