/// What a request's card has picked, which outlives the card: the text view makes the card again whenever it scrolls far out of sight.
@MainActor
final class RequestCardState {
  /// A permission card's checkbox that stops asking.
  var always = false
  /// A question form's picked options for each question, by position, Other last.
  var picked: [Set<Int>] = []
  /// A question form's typed Other answers.
  var typed: [String] = []
}
