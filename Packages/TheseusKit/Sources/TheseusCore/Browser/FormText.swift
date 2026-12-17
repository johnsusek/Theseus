import ClaudeEngine
import Foundation

extension JSONValue {
  /// The text form_input puts in a control: a whole number without a decimal point, even one too big for `Int`, and any other number
  /// as it is written.
  public var formText: String {
    if let string { return string }

    if let bool { return String(bool) }

    guard let number else { return "" }

    if let whole = Int(exactly: number) { return String(whole) }

    return number == number.rounded() ? Decimal(number).description : String(number)
  }
}
