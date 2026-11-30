import ClaudeEngine
import Foundation
import Testing

struct FavoritesTests {
  let models = [
    model("opus", "Opus", efforts: ["low", "medium", "high", "xhigh", "max"]),
    model("fable", "Fable", efforts: ["low", "medium", "high", "xhigh"]),
    model("haiku", "Haiku", efforts: nil)
  ]
  let favorites = [Favorite(model: "opus", effort: "medium", code: "om"), Favorite(model: "fable", effort: "xhigh", code: "fe"), Favorite(model: "haiku", code: "")]

  static func model(_ value: String, _ name: String, efforts: [String]?, resolved: String? = nil) -> InitializeInfo.Model {
    var json: [String: Any] = ["value": value, "displayName": name, "description": ""]
    json["supportedEffortLevels"] = efforts
    json["resolvedModel"] = resolved
    return try! JSONDecoder().decode(InitializeInfo.Model.self, from: JSONSerialization.data(withJSONObject: json))
  }

  @Test func prefixMatchesKnownCodeAndSpaces() throws {
    let match = try #require(Favorite.prefix(of: "fe:  do a thing", among: favorites))

    #expect(match.favorite.code == "fe")
    #expect(match.length == 5)
  }

  @Test func prefixIgnoresCase() {
    #expect(Favorite.prefix(of: "OM: hi", among: favorites)?.favorite.code == "om")
  }

  @Test func prefixNeedsColonAndSpace() {
    for draft in ["om hi", "om:hi", "om:", "om", "say om: hi", ": hi", "xx: hi"] {
      #expect(Favorite.prefix(of: draft, among: favorites) == nil, "\(draft)")
    }
  }

  @Test func prefixStopsAtNewline() {
    #expect(Favorite.prefix(of: "om:\nhi", among: favorites)?.length == 3)
  }

  @Test func emptyCodeNeverMatches() {
    #expect(Favorite.prefix(of: ": hi", among: [Favorite(model: "haiku", code: "")]) == nil)
  }

  @Test func defaultCodesUseInitials() {
    #expect(Favorite.defaultCode(model: models[0], effort: "medium") == "om")
    #expect(Favorite.defaultCode(model: models[1], effort: "xhigh") == "fe")
    #expect(Favorite.defaultCode(model: models[2], effort: nil) == "h")
  }

  @Test func titlesNameModelAndEffort() {
    #expect(favorites[1].title(among: models) == "Fable Extra High")
    #expect(favorites[2].title(among: models) == "Haiku")
    #expect(Favorite(model: "sonnet", effort: "high", code: "").title(among: models) == "sonnet High")
  }

  @Test func problemsNameWhatIsMissing() {
    #expect(favorites[0].problem(among: models) == nil)
    #expect(favorites[2].problem(among: models) == nil)
    #expect(Favorite(model: "sonnet", effort: "high", code: "").problem(among: models) == .missingModel)
    #expect(Favorite(model: "fable", effort: "max", code: "").problem(among: models) == .missingEffort)
  }

  @Test func appliedMatchesResolvedModelAndEffort() {
    let models = [Self.model("opus", "Opus", efforts: ["medium"], resolved: "claude-opus-5-5")]

    #expect(favorites[0].isApplied(model: "claude-opus-5-5", effort: "medium", among: models))
    #expect(!favorites[0].isApplied(model: "claude-opus-5-5", effort: "high", among: models))
    #expect(!favorites[0].isApplied(model: "opus", effort: "medium", among: models))
  }

  @Test func roundTripsThroughJSON() throws {
    let data = try JSONEncoder().encode(favorites)
    #expect(try JSONDecoder().decode([Favorite].self, from: data) == favorites)
  }
}
