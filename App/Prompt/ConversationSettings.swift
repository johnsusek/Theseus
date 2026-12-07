import Observation

/// What the conversation settings popover shows. Its conversation pushes the session's picks in, so an open popover follows them.
@MainActor @Observable
final class ConversationSettings {
  /// A model by its `value`, an effort level, or a permission mode by its raw value.
  struct Choice: Identifiable, Hashable {
    var id: String
    var title: String
  }

  struct FavoriteChoice: Identifiable, Hashable {
    /// Its place among the favorites.
    var id: Int
    var title: String
    var model: String
    var effort: String?
    /// Why the session cannot apply it, or nil when it can.
    var problem: String?
  }

  struct Picks: Equatable {
    /// One of `models` or `otherModels`.
    var model: String?
    /// Nil for a model without effort levels.
    var effort: String?
    var mode: String?
    var isFast = false
  }

  struct State: Equatable {
    var favorites: [FavoriteChoice] = []
    /// The current models, by family name.
    var models: [Choice] = []
    var otherModels: [Choice] = []
    /// The levels the session's model takes.
    var efforts: [Choice] = []
    var modes: [Choice] = []
    /// What the session has.
    var picks = Picks()
    var canPick = false
    var canPickFast = false
    var canSaveFavorite = false
  }

  var state = State()
  /// A pick made here shows at once and stays until the session has taken or refused it, so a control never snaps back in between.
  private var held: Picks?
  /// Picks sent to the session and not yet answered.
  @ObservationIgnored private var applying = 0
  @ObservationIgnored var onModel: (String) -> Void = { _ in }
  @ObservationIgnored var onEffort: (String) -> Void = { _ in }
  @ObservationIgnored var onMode: (String) -> Void = { _ in }
  @ObservationIgnored var onFast: (Bool) -> Void = { _ in }
  @ObservationIgnored var onFavorite: (Int) -> Void = { _ in }
  @ObservationIgnored var onSaveFavorite: () -> Void = {}
  @ObservationIgnored var onEditFavorites: () -> Void = {}

  var shown: Picks { held ?? state.picks }

  /// Shows `edit` ahead of the session, then runs the action that sends it.
  func pick(_ edit: (inout Picks) -> Void, then send: () -> Void) {
    var picked = shown
    edit(&picked)
    held = picked
    send()
  }

  func beginApplying() { applying += 1 }

  /// The session took or refused a pick. The held picks go once nothing is waiting.
  func endApplying() {
    applying -= 1

    if applying == 0 { held = nil }
  }
}
